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
            let table = fingerprint.aliases.table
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
            let table = fingerprint.aliases.table
            let languages = AppleIntelligenceAliasLanguage.values(siriLanguage: "en-US")
            for set in catalog {
                var saved = Set(fingerprint.modelsOnDisk[set.name] ?? [])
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
}
