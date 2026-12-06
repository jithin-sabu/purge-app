import Foundation
import Testing
@testable import Purge

/// Every macOS build Purge has a fingerprint of, from the row's Save Report
/// button (#387), checked against today's code. A new file that fails here is
/// a macOS change to look at before users find it. Add one per build in
/// `PurgeTests/Fixtures/AppleIntelligence/<macOS>-<build>.json`, and read
/// `scripts/diff-ai-fingerprint.py`'s output against the one before it.
@Suite("Every recorded macOS build still works with Purge's Apple Intelligence code")
struct AppleIntelligenceFingerprintTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/AppleIntelligence")

    static func fixtures() throws -> [(name: String, fingerprint: AppleIntelligenceFingerprint)] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
        return try names.map { name in
            (name, try AppleIntelligenceFingerprint.decode(Data(contentsOf: folder.appendingPathComponent(name))))
        }
    }

    private let catalog = AppleIntelligenceCatalog.sets

    /// The Siri language the report was taken in, from the language System
    /// Settings subscribed in, such as `language_zh_TW` → `zh-TW`. English
    /// when there is none.
    static func siriLanguage(of fingerprint: AppleIntelligenceFingerprint) -> String {
        let prefix = "language_"
        for row in fingerprint.subscriptions {
            if let value = row.usageAliases["com.apple.Settings.AppleIntelligence"], value.hasPrefix(prefix),
               !AppleIntelligenceAliasLanguage.isNeverSent(value) {
                return value.dropFirst(prefix.count).replacingOccurrences(of: "_", with: "-")
            }
        }
        return "en-US"
    }

    @Test func thereIsAtLeastOneBuild() throws {
        #expect(try Self.fixtures().map(\.name).contains("27.0-26A428.json"))
    }

    @Test func eachFileIsNamedForItsBuild() throws {
        for (name, fingerprint) in try Self.fixtures() {
            #expect(name == fingerprint.fileName)
            #expect(fingerprint.format == AppleIntelligenceFingerprint.currentFormat)
        }
    }

    /// Remove checks each set's asset type before it sends anything, and
    /// every call goes through these classes and methods.
    @Test func everySetMapsAndEveryCallIsThere() throws {
        for (name, fingerprint) in try Self.fixtures() {
            #expect(fingerprint.worker.error == nil, "\(name)")
            #expect(fingerprint.worker.probeError == nil, "\(name)")
            #expect(!fingerprint.worker.interface.isEmpty, "\(name)")
            for (call, present) in fingerprint.worker.interface {
                #expect(present, "\(name): \(call) is missing")
            }
            for set in catalog {
                #expect(fingerprint.worker.assetTypes[set.name] == .some(set.assetType), "\(name): \(set.name)")
            }
        }
    }

    /// The keys `AppleIntelligenceModelReader` reads from each record.
    @Test func theRecordsStillHaveTheKeysTheReaderReads() throws {
        for (name, fingerprint) in try Self.fixtures() {
            for key in ["assetID", "downloadedFilesystemBytes", "isOnFilesystem", "secureOperationEliminating"] {
                #expect(fingerprint.recordKeys.contains(key), "\(name): \(key)")
            }
        }
    }

    @Test func theAliasTableSurvivesTheRoundTrip() throws {
        for (name, fingerprint) in try Self.fixtures() {
            let table = fingerprint.aliases.table
            let again = AppleIntelligenceFingerprint.Aliases(table, sets: catalog.map(\.name))
            #expect(again == fingerprint.aliases, "\(name)")
        }
    }

    /// What the worker would send for `request` on that build: each alias's
    /// first value `isValid:error:` accepted there.
    private func sent(_ request: AppleIntelligenceRecoveryPlanner.Request, worker: AppleIntelligenceFingerprint.Worker)
        -> [String: String] {
        var aliases: [String: String] = [:]
        for (alias, candidates) in request.usageAliasCandidates {
            if let value = candidates.first(where: { (worker.acceptedValues[alias] ?? []).contains($0) }) {
                aliases[alias] = value
            }
        }
        return aliases
    }

    /// Without a snapshot, as after a removal by an older Purge, Download
    /// Again asks for something in every set, in each language tried.
    @Test func downloadAgainAsksForEverySetWithoutASnapshot() throws {
        for (name, fingerprint) in try Self.fixtures() {
            let table = fingerprint.table
            for siri in ["en-US", "zh-TW", "ko-KR", nil] as [String?] {
                let languages = AppleIntelligenceAliasLanguage.values(siriLanguage: siri)
                for set in catalog {
                    let request = AppleIntelligenceRecoveryPlanner.plan(
                        for: set, snapshot: nil, live: fingerprint.subscriptions, table: table,
                        osBuild: fingerprint.build, languageValues: languages)
                    let aliases = sent(request, worker: fingerprint.worker)
                    #expect(!aliases.isEmpty || !request.assetSetUsages.isEmpty,
                            "\(name), \(siri ?? "no Siri language"): nothing would be asked for \(set.name)")
                }
            }
        }
    }

    /// With a snapshot from that build, every saved model is asked for: by an
    /// alias value macOS accepts there, or by name. The saved models are what
    /// Apple's rows bring in, which is what the Mac downloads.
    @Test func downloadAgainCoversEverySavedModel() throws {
        for (name, fingerprint) in try Self.fixtures() {
            let table = fingerprint.table
            let languages = AppleIntelligenceAliasLanguage.values(siriLanguage: Self.siriLanguage(of: fingerprint))
            for set in catalog {
                var saved = Set(table.modelNames(forRecorded: fingerprint.modelsOnDisk[set.name] ?? [], in: set.name) ?? [])
                if saved.isEmpty {
                    saved = fingerprint.subscriptions.reduce(into: Set<String>()) {
                        $0.formUnion($1.models(for: set.name, table: table))
                    }
                }
                guard !saved.isEmpty else { continue }
                let snapshot = AppleIntelligenceSetSnapshot(
                    osBuild: fingerprint.build, savedAt: Date(), specifiers: saved.sorted(),
                    subscriptions: fingerprint.subscriptions)
                let request = AppleIntelligenceRecoveryPlanner.plan(
                    for: set, snapshot: snapshot, live: [], table: table,
                    osBuild: fingerprint.build, languageValues: languages)
                var covered = Set((request.assetSetUsages[set.name] ?? [:]).keys)
                for (alias, value) in sent(request, worker: fingerprint.worker) {
                    covered.formUnion(table.models(alias: alias, value: value, set: set.name))
                }
                #expect(saved.subtracting(covered).isEmpty,
                        "\(name): \(set.name) leaves out \(saved.subtracting(covered).sorted())")
            }
        }
    }

    /// The records on disk name many models differently from aliases and
    /// subscriptions. Code generation as a live Remove on 27.0 saved it: by
    /// the recorded specifiers, Download Again asked for nothing macOS knew.
    @Test func savedCodeGenerationModelsGoByTheirNames() throws {
        let fingerprint = try #require(try Self.fixtures().first { $0.name == "27.0-26A428.json" }).fingerprint
        let table = fingerprint.table
        let set = try #require(catalog.first { $0.name == "com.apple.MobileAsset.UAF.FM.CodeLM" })
        let recorded = [
            "com.apple.fm.code.generate_safety_guardrail.base", "com.apple.fm.code.generate_safety_guardrail.tokenizer",
            "com.apple.fm.code.generate_small_v1.base", "com.apple.fm.code.generate_small_v1.tokenizer",
            "com.apple.fm.code.generate_small_v3.base", "com.apple.fm.code.generate_small_v3.tokenizer",
        ]
        let names = try #require(table.modelNames(forRecorded: recorded + ["com.apple.fm.codelm.uaf.metadata"], in: set.name))
        #expect(names == recorded.map { $0 + ".generic" }.sorted())
        #expect(table.modelNames(forRecorded: ["com.apple.fm.language.instruct_300m.base.generic"], in: "com.apple.modelcatalog")
                == ["com.apple.fm.language.instruct_300m.base.generic"])

        let snapshot = AppleIntelligenceRecoveryPlanner.snapshot(
            of: AppleIntelligenceSetReading(set: set, recordsOnDisk: 6, eliminating: 0, latestBytes: 1,
                                            folder: .holdsFiles, specifiers: recorded + ["com.apple.fm.codelm.uaf.metadata"]),
            subscriptions: fingerprint.subscriptions, table: table, osBuild: fingerprint.build, at: Date())
        #expect(snapshot.specifiers == names)
        let request = AppleIntelligenceRecoveryPlanner.plan(
            for: set, snapshot: snapshot, live: [], table: table, osBuild: fingerprint.build,
            languageValues: AppleIntelligenceAliasLanguage.values(siriLanguage: "en-US"))
        let aliases = sent(request, worker: fingerprint.worker)
        #expect(!aliases.isEmpty, "an alias asks for Code generation")
        var covered = Set((request.assetSetUsages[set.name] ?? [:]).keys)
        for (alias, value) in aliases { covered.formUnion(table.models(alias: alias, value: value, set: set.name)) }
        #expect(Set(names).subtracting(covered).isEmpty)
    }
}
