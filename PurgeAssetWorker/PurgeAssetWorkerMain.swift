import Foundation

/// Throwaway child process for Purge's two private Apple Intelligence calls
/// (issue #133): releasing the model sets and asking for them again. Purge runs
/// it as `io.getpurge.assetworker <op> <json>` from its own bundle, once per
/// call, and reads one JSON object back on stdout. A changed private interface
/// crashes this process, which Purge reports as such, and never Purge itself.
///
/// Ops: `load`, `asset-type` {assetSet}, `reset` {assetSets}, `unsubscribe`
/// {subscriber, names}, `subscribe` {subscriber, subscriptions: [{name,
/// usageAliasCandidates, assetSetUsages}]}, where each alias lists the values
/// to try in order and gets the first this macOS knows. Two ops send nothing
/// to the service: `validate` takes `subscribe`'s input and only checks it,
/// and `fingerprint` {assetSets, aliases: {alias: [values]}} reports what this
/// macOS has (#387). Every op refuses what it is not given:
/// a reset with no sets is never sent, because the service reads that as all.
@main
enum PurgeAssetWorkerMain {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let op = arguments.first else {
            reply(["ok": false, "error": "no op"])
            return
        }
        let input: [String: Any]
        if arguments.count > 1, let data = arguments[1].data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            input = object
        } else {
            input = [:]
        }
        do {
            reply(["ok": true, "result": try perform(op, input)])
        } catch {
            var failure: [String: Any] = ["ok": false, "error": describe(error)]
            // The domain and code go apart from the text, so Purge can put the
            // well-known ones in plain words and keep the whole text for the
            // details (#343). The worker's own refusals have neither.
            if !(error is UnifiedAssetCalls.CallError) {
                let nsError = error as NSError
                failure["errorDomain"] = nsError.domain
                failure["errorCode"] = nsError.code
                failure["errorSummary"] = summary(nsError)
            }
            reply(failure)
        }
    }

    private static func reply(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: jsonSafe(object)) else {
            FileHandle.standardOutput.write(Data("{\"ok\":false,\"error\":\"reply could not be encoded\"}".utf8))
            return
        }
        FileHandle.standardOutput.write(data)
    }

    /// The error without its userInfo: short enough for one line.
    private static func summary(_ error: NSError) -> String {
        "\(error.domain) \(error.code): \(error.localizedDescription)"
    }

    private static func describe(_ error: Error) -> String {
        if let failure = error as? UnifiedAssetCalls.CallError { return failure.description }
        let nsError = error as NSError
        var parts = [summary(nsError)]
        if let reason = nsError.localizedFailureReason { parts.append(reason) }
        for (key, value) in nsError.userInfo
        where key != NSLocalizedDescriptionKey && key != NSLocalizedFailureReasonErrorKey {
            parts.append("\(key): \(value)")
        }
        return parts.joined(separator: "; ")
    }

    private static func string(_ input: [String: Any], _ key: String) throws -> String {
        guard let value = input[key] as? String, !value.isEmpty else {
            throw UnifiedAssetCalls.CallError("worker input has no \(key)")
        }
        return value
    }

    private static func perform(_ op: String, _ input: [String: Any]) throws -> [String: Any] {
        switch op {
        case "load":
            try UnifiedAssetCalls.load()
            return ["available": true]

        case "asset-type":
            let set = try string(input, "assetSet")
            if let type = try UnifiedAssetCalls.assetType(forSet: set) {
                return ["assetType": type]
            }
            return ["assetType": NSNull()]

        case "reset":
            guard let sets = input["assetSets"] as? [String], !sets.isEmpty,
                  sets.allSatisfy({ !$0.isEmpty })
            else { throw UnifiedAssetCalls.CallError("refusing a reset with no asset sets") }
            try UnifiedAssetCalls.send(["Operation": "ResetAssetSets", "AssetSets": sets], timeout: 120)
            return ["reset": sets]

        case "unsubscribe":
            let subscriber = try string(input, "subscriber")
            guard let names = input["names"] as? [String], !names.isEmpty else {
                throw UnifiedAssetCalls.CallError("no subscription names")
            }
            try UnifiedAssetCalls.send([
                "Operation": "Unsubscribe", "Subscriber": subscriber, "Subscriptions": names, "UserInitiated": true,
            ], timeout: 60)
            return ["unsubscribed": names]

        case "subscribe":
            let subscriber = try string(input, "subscriber")
            let checked = try checkedSubscriptions(input)
            try UnifiedAssetCalls.send([
                "Operation": "Subscribe", "Subscriber": subscriber, "Subscriptions": checked.subscriptions,
                "UserInitiated": true,
            ], timeout: 60)
            return [
                "subscribed": checked.names,
                "usageAliases": checked.aliases,
                "leftOut": checked.leftOut,
            ]

        case "validate":
            // subscribe's checks, and nothing sent: no row is written (#387).
            let checked = try checkedSubscriptions(input)
            return ["valid": checked.names, "usageAliases": checked.aliases, "leftOut": checked.leftOut]

        case "fingerprint":
            let sets = (input["assetSets"] as? [String] ?? []).filter { !$0.isEmpty }
            let aliases = input["aliases"] as? [String: [String]] ?? [:]
            var types: [String: Any] = [:]
            for set in sets { types[set] = ((try? UnifiedAssetCalls.assetType(forSet: set)) ?? nil) ?? NSNull() }
            // A probe that throws, as when the validator is gone, ends the
            // probing but keeps the asset types and the interface report,
            // which say what changed.
            var accepted: [String: [String]] = [:]
            var probeError: Any = NSNull()
            do {
                for alias in aliases.keys.sorted() {
                    accepted[alias] = try (aliases[alias] ?? []).sorted().filter {
                        try UnifiedAssetCalls.accepts(alias: alias, value: $0)
                    }
                }
            } catch {
                probeError = describe(error)
            }
            return [
                "assetTypes": types, "interface": UnifiedAssetCalls.interfaceReport(sampleSet: sets.first),
                "acceptedValues": accepted, "probeError": probeError,
            ]

        default:
            throw UnifiedAssetCalls.CallError("unknown op \(op)")
        }
    }

    /// The subscriptions in `input`, each alias set to the first value this
    /// macOS knows and each checked with `isValid:error:`. Sends nothing.
    private static func checkedSubscriptions(_ input: [String: Any]) throws
        -> (subscriptions: [AnyObject], names: [String], aliases: [String: [String: String]], leftOut: [String: [String]]) {
        guard let requests = input["subscriptions"] as? [[String: Any]], !requests.isEmpty else {
            throw UnifiedAssetCalls.CallError("no subscriptions")
        }
        var subscriptions: [AnyObject] = []
        var sentAliases: [String: [String: String]] = [:]
        var leftOut: [String: [String]] = [:]
        for request in requests {
            let name = try string(request, "name")
            // A model this macOS doesn't know would fail the whole request,
            // so it is left out like an unknown alias (#387).
            var usages: [String: [String: String]] = [:]
            for (set, models) in request["assetSetUsages"] as? [String: [String: String]] ?? [:] {
                for model in models.keys.sorted() {
                    if try UnifiedAssetCalls.accepts(model: model, inSet: set) {
                        usages[set, default: [:]][model] = models[model]
                    } else {
                        leftOut[name, default: []].append("\(set) \(model)")
                    }
                }
            }
            let candidates = request["usageAliasCandidates"] as? [String: [String]] ?? [:]
            // Each alias gets the first value this macOS knows. One it knows
            // no value for is left out rather than failing the whole request,
            // the way 27.2's removed GenerativePlayground alias did (#385).
            var aliases: [String: String] = [:]
            for alias in candidates.keys.sorted() {
                if let value = try UnifiedAssetCalls.firstKnownValue(forAlias: alias, candidates: candidates[alias] ?? []) {
                    aliases[alias] = value
                } else {
                    leftOut[name, default: []].append(alias)
                }
            }
            // A subscription with nothing left in it would ask for nothing.
            guard !aliases.isEmpty || !usages.isEmpty else {
                throw UnifiedAssetCalls.CallError(
                    "this macOS knows none of the usage aliases or models for \(name): "
                        + (leftOut[name] ?? []).joined(separator: ", "))
            }
            sentAliases[name] = aliases
            subscriptions.append(try UnifiedAssetCalls.makeSubscription(name: name, assetSetUsages: usages, usageAliases: aliases))
        }
        return (subscriptions, requests.compactMap { $0["name"] as? String }, sentAliases, leftOut)
    }

    /// JSON can hold strings, numbers, bools, arrays and dictionaries; anything
    /// else a reply carries becomes its description rather than failing the reply.
    private static func jsonSafe(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]:
            var out: [String: Any] = [:]
            for (key, inner) in dictionary { out[key] = jsonSafe(inner) }
            return out
        case let array as [Any]:
            return array.map(jsonSafe)
        case is String, is NSNumber, is NSNull:
            return value
        default:
            return String(describing: value)
        }
    }
}
