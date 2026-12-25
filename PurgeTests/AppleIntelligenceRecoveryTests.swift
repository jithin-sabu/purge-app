import Foundation
import SQLite3
import Testing
@testable import Purge

/// Download Again reads Apple's setup from the Mac instead of a fixed copy
/// (#387): the usage alias plists, Apple's own subscriptions, and what each
/// set held before Purge removed it.
@Suite("Download Again asks for what the Mac had, from the Mac's own setup")
struct AppleIntelligenceRecoveryTests {
    private typealias Planner = AppleIntelligenceRecoveryPlanner
    private let catalog = AppleIntelligenceCatalog.sets
    private var core: AppleIntelligenceModelSet { catalog[0] }
    private var visual: AppleIntelligenceModelSet { catalog[1] }
    private var code: AppleIntelligenceModelSet { catalog[2] }
    private var cleanUp: AppleIntelligenceModelSet { catalog[3] }

    // MARK: Real rows from macOS 27.0 (26A428)

    /// `model-catalog`'s row for System Settings, as `UAFAssetSubscriptions.db` holds it.
    static let settingsRow = Data(base64Encoded: "YnBsaXN0MDDUAQIDBAUGBwpYJHZlcnNpb25ZJGFyY2hpdmVyVCR0b3BYJG9iamVjdHMSAAGGoF8QD05TS2V5ZWRBcmNoaXZlctEICVRyb290gAGpCwwXGB4kKissVSRudWxs1Q0ODxAREhMUFRZaZXhwaXJhdGlvblYkY2xhc3NUbmFtZVlhc3NldFNldHNcdXNhZ2VBbGlhc2VzgACACIACgAOABV8QMGNvbS5hcHBsZS5TZXR0aW5ncy5BcHBsZUludGVsbGlnZW5jZV9sYW5ndWFnZV9lbtMZGg4bHB1XTlMua2V5c1pOUy5vYmplY3RzoKCABNIfICEiWiRjbGFzc25hbWVYJGNsYXNzZXNcTlNEaWN0aW9uYXJ5oiEjWE5TT2JqZWN00xkaDiUnHaEmgAahKIAHgARfECRjb20uYXBwbGUuU2V0dGluZ3MuQXBwbGVJbnRlbGxpZ2VuY2VbbGFuZ3VhZ2VfZW7SHyAtLl8QF1VBRkFzc2V0U2V0U3Vic2NyaXB0aW9uoi8jXxAXVUFGQXNzZXRTZXRTdWJzY3JpcHRpb24ACAARABoAJAApADIANwBJAEwAUQBTAF0AYwBuAHkAgACFAI8AnACeAKAAogCkAKYA2QDgAOgA8wD0APUA9wD8AQcBEAEdASABKQEwATIBNAE2ATgBOgFhAW0BcgGMAY8AAAAAAAACAQAAAAAAAAAwAAAAAAAAAAAAAAAAAAABqQ==")!

    /// `model-catalog`'s only Code generation row, which names the stale v1 models.
    static let codeRow = Data(base64Encoded: "YnBsaXN0MDDUAQIDBAUGBwpYJHZlcnNpb25ZJGFyY2hpdmVyVCR0b3BYJG9iamVjdHMSAAGGoF8QD05TS2V5ZWRBcmNoaXZlctEICVRyb290gAGpCwwXGB4kKissVSRudWxs1Q0ODxAREhMUFRZaZXhwaXJhdGlvblYkY2xhc3NUbmFtZVlhc3NldFNldHNcdXNhZ2VBbGlhc2VzgACACIACgAOABV8QJXJlcXVlc3QtcmVzb3VyY2VzLWtleS5jb2RlbG1fc21hbGxfdjHTGRoOGxwdV05TLmtleXNaTlMub2JqZWN0c6CggATSHyAhIlokY2xhc3NuYW1lWCRjbGFzc2VzXE5TRGljdGlvbmFyeaIhI1hOU09iamVjdNMZGg4lJx2hJoAGoSiAB4AEXxAlY29tLmFwcGxlLm1vZGVsY2F0YWxvZy5taWdyYXRpb24uMTguMl8QJXJlcXVlc3QtcmVzb3VyY2VzLWtleS1jb2RlbG1fc21hbGxfdjHSHyAtLl8QF1VBRkFzc2V0U2V0U3Vic2NyaXB0aW9uoi8jXxAXVUFGQXNzZXRTZXRTdWJzY3JpcHRpb24ACAARABoAJAApADIANwBJAEwAUQBTAF0AYwBuAHkAgACFAI8AnACeAKAAogCkAKYAzgDVAN0A6ADpAOoA7ADxAPwBBQESARUBHgElAScBKQErAS0BLwFXAX8BhAGeAaEAAAAAAAACAQAAAAAAAAAwAAAAAAAAAAAAAAAAAAABuw==")!

    /// Purge's own Code generation request, which names its models directly.
    static let purgeCodeRow = Data(base64Encoded: "YnBsaXN0MDDUAQIDBAUGBwpYJHZlcnNpb25ZJGFyY2hpdmVyVCR0b3BYJG9iamVjdHMSAAGGoF8QD05TS2V5ZWRBcmNoaXZlctEICVRyb290gAGvEBILDBcYICE1Njc4OTo7PD0+REhVJG51bGzVDQ4PEBESExQVFlpleHBpcmF0aW9uViRjbGFzc1RuYW1lWWFzc2V0U2V0c1x1c2FnZUFsaWFzZXOAAIARgAKAA4AQXxAQY29kZUludGVsbGlnZW5jZdMZGg4bHR9XTlMua2V5c1pOUy5vYmplY3RzoRyABKEegAWAD18QI2NvbS5hcHBsZS5Nb2JpbGVBc3NldC5VQUYuRk0uQ29kZUxN0xkaDiIrH6gjJCUmJygpKoAGgAeACIAJgAqAC4AMgA2oLCwsLCwsLCyADoAOgA6ADoAOgA6ADoAOgA9fEDVjb20uYXBwbGUuZm0uY29kZS5nZW5lcmF0ZV9zbWFsbF92My50b2tlbml6ZXIuZ2VuZXJpY18QNmNvbS5hcHBsZS5mbS5jb2RlLmdlbmVyYXRlX3NtYWxsX3YzLmJhc2UuZHJhZnQuZ2VuZXJpY18QMGNvbS5hcHBsZS5mbS5jb2RlLmdlbmVyYXRlX3NtYWxsX3YzLmJhc2UuZ2VuZXJpY18QNWNvbS5hcHBsZS5mbS5jb2RlLmdlbmVyYXRlX2xhcmdlX3YzLnRva2VuaXplci5nZW5lcmljXxAwY29tLmFwcGxlLmZtLmNvZGUuZ2VuZXJhdGVfbGFyZ2VfdjMuYmFzZS5nZW5lcmljXxA9Y29tLmFwcGxlLmZtLmNvZGUuZ2VuZXJhdGVfc2FmZXR5X2d1YXJkcmFpbC50b2tlbml6ZXIuZ2VuZXJpY18QNmNvbS5hcHBsZS5mbS5jb2RlLmdlbmVyYXRlX2xhcmdlX3YzLmJhc2UuZHJhZnQuZ2VuZXJpY18QOGNvbS5hcHBsZS5mbS5jb2RlLmdlbmVyYXRlX3NhZmV0eV9ndWFyZHJhaWwuYmFzZS5nZW5lcmljV0VOQUJMRUTSP0BBQlokY2xhc3NuYW1lWCRjbGFzc2VzXE5TRGljdGlvbmFyeaJBQ1hOU09iamVjdNMZGg5FRh+goIAP0j9ASUpfEBdVQUZBc3NldFNldFN1YnNjcmlwdGlvbqJLQ18QF1VBRkFzc2V0U2V0U3Vic2NyaXB0aW9uAAgAEQAaACQAKQAyADcASQBMAFEAUwBoAG4AeQCEAIsAkACaAKcAqQCrAK0ArwCxAMQAywDTAN4A4ADiAOQA5gDoAQ4BFQEeASABIgEkASYBKAEqASwBLgE3ATkBOwE9AT8BQQFDAUUBRwFJAYEBugHtAiUCWAKYAtEDDAMUAxkDJAMtAzoDPQNGA00DTgNPA1EDVgNwA3MAAAAAAAACAQAAAAAAAABMAAAAAAAAAAAAAAAAAAADjQ==")!

    // MARK: Subscriptions database

    @Test func decodesApplesArchivedSubscriptions() throws {
        let settings = try #require(AppleIntelligenceSubscriptionDatabase.decode(Self.settingsRow))
        #expect(settings.name == "com.apple.Settings.AppleIntelligence_language_en")
        #expect(settings.usageAliases == ["com.apple.Settings.AppleIntelligence": "language_en"])
        #expect(settings.assetSetUsages.isEmpty)

        let purge = try #require(AppleIntelligenceSubscriptionDatabase.decode(Self.purgeCodeRow))
        #expect(purge.name == "codeIntelligence")
        #expect(purge.usageAliases.isEmpty)
        let models = try #require(purge.assetSetUsages["com.apple.MobileAsset.UAF.FM.CodeLM"])
        #expect(models.count == 8)
        #expect(models["com.apple.fm.code.generate_small_v3.base.generic"] == "ENABLED")
    }

    @Test func refusesWhatIsNotASubscription() {
        #expect(AppleIntelligenceSubscriptionDatabase.decode(Data("not a plist".utf8)) == nil)
        let plain = try? PropertyListSerialization.data(fromPropertyList: ["name": "x"], format: .binary, options: 0)
        #expect(AppleIntelligenceSubscriptionDatabase.decode(plain ?? Data()) == nil)
    }

    /// Purge never copies its own rows, and a name kept once per user is read once.
    @Test func readsADatabaseLaidOutLikeApples() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("UAFAssetSubscriptions.db").path

        var handle: OpaquePointer?
        #expect(sqlite3_open(path, &handle) == SQLITE_OK)
        sqlite3_exec(handle, "CREATE TABLE Subscriptions (k0 TEXT NOT NULL, k1 TEXT NOT NULL, k2 BLOB, k3 REAL, k4 TEXT NOT NULL, k5 REAL)", nil, nil, nil)
        let rows: [(String, Data, String)] = [
            ("model-catalog", Self.settingsRow, "user-a"),
            ("model-catalog", Self.settingsRow, "user-b"),
            ("model-catalog", Self.codeRow, "user-a"),
            ("io.getpurge.app", Self.purgeCodeRow, "user-a"),
        ]
        for (subscriber, blob, user) in rows {
            var statement: OpaquePointer?
            sqlite3_prepare_v2(handle, "INSERT INTO Subscriptions (k0, k1, k2, k4) VALUES (?, 'n', ?, ?)", -1, &statement, nil)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, subscriber, -1, transient)
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(blob.count), transient) }
            sqlite3_bind_text(statement, 3, user, -1, transient)
            #expect(sqlite3_step(statement) == SQLITE_DONE)
            sqlite3_finalize(statement)
        }
        sqlite3_close(handle)

        // Another app's row, and Apple's own under another service, by name.
        for (subscriber, blob) in [("dev.local.captions", Self.purgeCodeRow), ("com.apple.siri.uaf", Self.settingsRow)] {
            var statement: OpaquePointer?
            #expect(sqlite3_open(path, &handle) == SQLITE_OK)
            sqlite3_prepare_v2(handle, "INSERT INTO Subscriptions (k0, k1, k2, k4) VALUES (?, 'n', ?, 'user-c')", -1, &statement, nil)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, subscriber, -1, transient)
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(blob.count), transient) }
            #expect(sqlite3_step(statement) == SQLITE_DONE)
            sqlite3_finalize(statement)
            sqlite3_close(handle)
        }

        let read = AppleIntelligenceSubscriptionDatabase.read(path: path)
        #expect(read.map(\.name) == [
            "com.apple.Settings.AppleIntelligence_language_en",
            "request-resources-key.codelm_small_v1",
        ])
        #expect(AppleIntelligenceSubscriptionDatabase.read(path: folder.appendingPathComponent("missing.db").path).isEmpty)
    }

    /// Only Apple's subscribers are copied, and model-catalog's row wins a
    /// name another Apple service also uses.
    @Test func onlyApplesRowsAreCopied() {
        #expect(AppleIntelligenceSubscriptionDatabase.isApples("model-catalog"))
        #expect(AppleIntelligenceSubscriptionDatabase.isApples("com.apple.siri.uaf"))
        #expect(!AppleIntelligenceSubscriptionDatabase.isApples("io.getpurge.app"))
        #expect(!AppleIntelligenceSubscriptionDatabase.isApples("dev.local.hindicaptions"))
        #expect(!AppleIntelligenceSubscriptionDatabase.isApples("com.apple"))

        let read = AppleIntelligenceSubscriptionDatabase.subscriptions(from: [
            (subscriber: "com.apple.other", archive: Self.purgeCodeRow),
            (subscriber: "dev.local.captions", archive: Self.settingsRow),
            (subscriber: "model-catalog", archive: Self.purgeCodeRow),
        ])
        #expect(read.map(\.name) == ["codeIntelligence"])
    }

    /// The worker sends to the asset service only from `reset`,
    /// `unsubscribe` and `subscribe`. `validate` runs when the confirmation
    /// opens and `fingerprint` from Save Report, so either sending anything
    /// would reach the service with no click (#387).
    @Test func onlyThreeWorkerOpsSendAnything() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("PurgeAssetWorker")
        let main = try String(contentsOf: root.appendingPathComponent("PurgeAssetWorkerMain.swift"), encoding: .utf8)
        var op: String?
        var sendsByOp: [String: Int] = [:]
        var opsSeen: [String] = []
        for line in main.split(separator: "\n", omittingEmptySubsequences: false) {
            let code = line.trimmingCharacters(in: .whitespaces)
            guard !code.hasPrefix("//") else { continue }
            if code.hasPrefix("case \""), let name = code.split(separator: "\"").dropFirst().first {
                op = String(name)
                opsSeen.append(String(name))
            } else if code.hasPrefix("default:") || code.contains(" func ") {
                op = nil
            }
            if code.contains("send(") {
                sendsByOp[op ?? "outside an op", default: 0] += 1
            }
        }
        #expect(opsSeen.contains("validate") && opsSeen.contains("fingerprint"))
        #expect(Set(sendsByOp.keys) == ["reset", "unsubscribe", "subscribe"], "\(sendsByOp)")

        // In the calls file, only `send` itself reaches a Mach service.
        let calls = try String(contentsOf: root.appendingPathComponent("UnifiedAssetCalls.swift"), encoding: .utf8)
        var function: String?
        for line in calls.split(separator: "\n", omittingEmptySubsequences: false) {
            let code = line.trimmingCharacters(in: .whitespaces)
            guard !code.hasPrefix("//") else { continue }
            if let range = code.range(of: "func ") {
                function = String(code[range.upperBound...].prefix { $0 != "(" && $0 != "<" })
            }
            if code.contains("NSXPCConnection(") || code.contains("AppleIntelligenceModelRoute.send") {
                #expect(function == "send", "\(function ?? "?") opens a connection: \(code)")
            }
        }
    }

    // MARK: Alias table

    private func aliasPlist(_ alias: String, _ values: [String: [String: [String]]]) throws -> Data {
        let body = values.mapValues { sets in
            sets.mapValues { models in Dictionary(uniqueKeysWithValues: models.map { ($0, "ENABLED") }) }
        }
        return try PropertyListSerialization.data(
            fromPropertyList: ["FileType": "UsageAliasConfiguration", "UsageAliasName": alias, "UsageAliasValues": body],
            format: .xml, options: 0)
    }

    /// Both 27.0 layouts are read: `<alias>.plist` with every value, and
    /// `<alias>/<value>.plist`. `Deprecated/` values count only where no
    /// current file has them.
    @Test func readsBothLayoutsAndDeprecatedValues() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        try manager.createDirectory(at: root.appendingPathComponent("GenerativeEdit.CleanUp"), withIntermediateDirectories: true)
        try manager.createDirectory(at: root.appendingPathComponent("Deprecated/GenerativeEdit.CleanUp"), withIntermediateDirectories: true)
        let cleanUpModels = [cleanUp.name: ["com.apple.fm.photos.genedit.magiccleanup.generic"]]
        try aliasPlist("GenerativeEdit.CleanUp", ["language_en": cleanUpModels, "language_zh": cleanUpModels])
            .write(to: root.appendingPathComponent("GenerativeEdit.CleanUp.plist"))
        try aliasPlist("GenerativeEdit.CleanUp", ["language_en": cleanUpModels])
            .write(to: root.appendingPathComponent("GenerativeEdit.CleanUp/language_en.plist"))
        try aliasPlist("GenerativeEdit.CleanUp", ["default": cleanUpModels, "language_en": cleanUpModels])
            .write(to: root.appendingPathComponent("Deprecated/GenerativeEdit.CleanUp/default.plist"))
        try Data("not a plist".utf8).write(to: root.appendingPathComponent("broken.plist"))

        let table = try #require(AppleIntelligenceAliasTable.read(root: root.path))
        #expect(table.current["GenerativeEdit.CleanUp"]?.keys.sorted() == ["language_en", "language_zh"])
        #expect(table.deprecated["GenerativeEdit.CleanUp"]?.keys.sorted() == ["default"])
        #expect(table.knows(alias: "GenerativeEdit.CleanUp", value: "default"))
        #expect(!table.knows(alias: "GenerativeEdit.CleanUp", value: "language_fr"))
        #expect(table.models(alias: "GenerativeEdit.CleanUp", value: "default", set: cleanUp.name)
            == ["com.apple.fm.photos.genedit.magiccleanup.generic"])
        #expect(table.aliases(naming: cleanUp.name) == ["GenerativeEdit.CleanUp"])
        #expect(AppleIntelligenceAliasTable.read(root: root.appendingPathComponent("missing").path) == nil)
    }

    /// Records on disk name a model by its `AutoAssetSpecifierTemplate`,
    /// and aliases by its `AssetName`. Only the ones that differ are kept.
    @Test func readsHowRecordsNameEachModel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func asset(_ name: String, _ specifier: String) -> [String: Any] {
            ["AssetName": name, "Expansions": [["AutoAssetSpecifierTemplate": specifier, "RequiredUsageTypes": [name]]]]
        }
        let codeLM: [String: Any] = [
            "AssetSetName": "com.apple.MobileAsset.UAF.FM.CodeLM",
            "MetadataAsset": "com.apple.fm.codelm.uaf.metadata",
            "Assets": [
                asset("com.apple.fm.code.generate_small_v3.base.generic", "com.apple.fm.code.generate_small_v3.base"),
                asset("com.apple.fm.code.same.generic", "com.apple.fm.code.same.generic"),
                ["AssetName": "com.apple.fm.codelm.uaf.metadata",
                 "Expansions": [["AutoAssetSpecifierTemplate": "com.apple.fm.codelm.uaf.metadata"]]],
            ],
        ]
        try PropertyListSerialization.data(fromPropertyList: codeLM, format: .xml, options: 0)
            .write(to: root.appendingPathComponent("com.apple.MobileAsset.UAF.FM.CodeLM.plist"))
        try Data("not a plist".utf8).write(to: root.appendingPathComponent("broken.plist"))

        let names = AppleIntelligenceAliasTable.readAssetNames(root: root.path)
        #expect(names == ["com.apple.MobileAsset.UAF.FM.CodeLM": [
            "com.apple.fm.code.generate_small_v3.base": ["com.apple.fm.code.generate_small_v3.base.generic"],
            "com.apple.fm.codelm.uaf.metadata": [],
        ]])
        let table = AppleIntelligenceAliasTable(assetNames: names)
        #expect(table.modelNames(forRecorded: ["com.apple.fm.code.generate_small_v3.base", "com.apple.fm.code.same.generic",
                                               "com.apple.fm.codelm.uaf.metadata"],
                                 in: "com.apple.MobileAsset.UAF.FM.CodeLM")
            == ["com.apple.fm.code.generate_small_v3.base.generic", "com.apple.fm.code.same.generic"])
        #expect(AppleIntelligenceAliasTable.readAssetNames(root: root.appendingPathComponent("missing").path).isEmpty)
    }

    // MARK: Planner

    private let coreModels = ["m.base", "m.tokenizer", "m.safety"]

    /// A table shaped like 27.0's: Settings brings in the core models,
    /// Keyboard Emoji the image models and two core ones, Clean Up has only
    /// English and Chinese, and Code generation's models sit behind the
    /// migration alias, one value per model version.
    private var table: AppleIntelligenceAliasTable {
        var table = AppleIntelligenceAliasTable()
        let overrides = "com.apple.MobileAsset.UAF.FM.Overrides"
        table.add(alias: "com.apple.Settings.AppleIntelligence", values: [
            "language_en": [core.name: coreModels, overrides: ["o.config"]],
            "language_zh": [core.name: coreModels],
            "default": [core.name: coreModels],
        ], deprecated: false)
        table.add(alias: "VisualGeneration.KeyboardEmojiGenerator", values: [
            "language_en": [visual.name: ["v.upscaler", "v.conditioning"], core.name: ["m.base", "m.safety"]],
            "language_zh": [visual.name: ["v.upscaler", "v.conditioning"], core.name: ["m.base", "m.safety"]],
        ], deprecated: false)
        table.add(alias: "memoryCreation.Storyteller", values: [
            "language_en": [core.name: ["m.storyteller"]],
        ], deprecated: false)
        table.add(alias: "GenerativeEdit.CleanUp", values: [
            "language_en": [cleanUp.name: ["c.cleanup"]],
            "language_zh": [cleanUp.name: ["c.cleanup"]],
        ], deprecated: false)
        table.add(alias: "com.apple.modelcatalog.migration.18.2", values: [
            "request-resources-key-codelm_small_v1": [code.name: ["code.small_v1.base", "code.small_v1.tokenizer"]],
            "request-resources-key-codelm_small_v3": [code.name: ["code.small_v3.base", "code.small_v3.tokenizer"]],
            "request-resources-key-codelm_large_v3": [code.name: ["code.large_v3.base"]],
        ], deprecated: false)
        // Every set's asset plist read, with no names that differ.
        table.assetNames = Dictionary(uniqueKeysWithValues: catalog.map { ($0.name, [:]) })
        return table
    }

    private let settingsRow = AppleIntelligenceSavedSubscription(
        name: "com.apple.Settings.AppleIntelligence_language_en",
        usageAliases: ["com.apple.Settings.AppleIntelligence": "language_en"], assetSetUsages: [:])
    private let emojiRow = AppleIntelligenceSavedSubscription(
        name: "VisualGeneration.KeyboardEmojiGenerator_language_en",
        usageAliases: ["VisualGeneration.KeyboardEmojiGenerator": "language_en"], assetSetUsages: [:])
    private let codeRow = AppleIntelligenceSavedSubscription(
        name: "request-resources-key.codelm_small_v1",
        usageAliases: ["com.apple.modelcatalog.migration.18.2": "request-resources-key-codelm_small_v1"],
        assetSetUsages: [:])

    private func snapshot(_ specifiers: [String], rows: [AppleIntelligenceSavedSubscription] = [], build: String = "26A428")
        -> AppleIntelligenceSetSnapshot {
        AppleIntelligenceSetSnapshot(osBuild: build, savedAt: Date(), specifiers: specifiers, subscriptions: rows)
    }

    private let english = AppleIntelligenceAliasLanguage.values(siriLanguage: "en-US")

    /// Apple's own row covers the saved models, so it goes as it is, and
    /// nothing goes by name.
    @Test func applesRowCoversTheSavedModels() {
        let request = Planner.plan(
            for: core, snapshot: snapshot(coreModels, rows: [settingsRow]), live: [emojiRow],
            table: table, osBuild: "26A428", languageValues: english)
        #expect(request.name == "foundationModels")
        #expect(request.usageAliasCandidates == ["com.apple.Settings.AppleIntelligence": ["language_en"]])
        #expect(request.assetSetUsages.isEmpty)
        #expect(request.sources == [.appleSubscription(settingsRow.name)])
    }

    /// The fewest that cover: the row that covers two of three models is
    /// left out once one covers all three.
    @Test func picksTheFewestThatCover() {
        let request = Planner.plan(
            for: core, snapshot: snapshot(coreModels + ["m.storyteller"]), live: [emojiRow, settingsRow],
            table: table, osBuild: "26A428", languageValues: english)
        #expect(request.sources == [.appleSubscription(settingsRow.name), .alias("memoryCreation.Storyteller")])
        #expect(request.usageAliasCandidates["VisualGeneration.KeyboardEmojiGenerator"] == nil)
        #expect(request.usageAliasCandidates["memoryCreation.Storyteller"] == ["language_en", "default"].filter {
            table.knows(alias: "memoryCreation.Storyteller", value: $0)
        })
    }

    /// No row asks for Clean Up on 27.0, so its alias comes from the table,
    /// with the Siri language values macOS knows for it.
    @Test func cleanUpComesFromTheAliasTable() {
        let chinese = AppleIntelligenceAliasLanguage.values(siriLanguage: "zh-TW")
        let request = Planner.plan(
            for: cleanUp, snapshot: snapshot(["c.cleanup"]), live: [settingsRow],
            table: table, osBuild: "26A428", languageValues: chinese)
        #expect(request.usageAliasCandidates == ["GenerativeEdit.CleanUp": ["language_zh", "language_en"]])
        #expect(request.sources == [.alias("GenerativeEdit.CleanUp")])
    }

    /// Apple's Code generation row names stale v1 models. With v3 saved, the
    /// row brings nothing in, and the migration alias's v3 value goes instead.
    @Test func staleCodeRowLosesToTheSavedModels() {
        let saved = ["code.small_v3.base", "code.small_v3.tokenizer", "code.large_v3.base"]
        let request = Planner.plan(
            for: code, snapshot: snapshot(saved, rows: [codeRow]), live: [],
            table: table, osBuild: "26A428", languageValues: english)
        #expect(request.usageAliasCandidates == [
            "com.apple.modelcatalog.migration.18.2": ["request-resources-key-codelm_small_v3"],
        ])
        // One value per alias, so the large model goes by name.
        #expect(request.assetSetUsages == [code.name: ["code.large_v3.base": "ENABLED"]])
        #expect(request.sources == [.alias("com.apple.modelcatalog.migration.18.2"), .byName(1)])
    }

    /// Names saved on another build may have been renamed since (#305), so
    /// they are not sent. The request falls back to Apple's rows and pared's
    /// aliases and models, as resolved by today's table.
    @Test func savedNamesFromAnotherBuildAreNotSent() {
        let request = Planner.plan(
            for: code, snapshot: snapshot(["code.small_v3.base"], build: "26B123"), live: [],
            table: table, osBuild: "26C5035r", languageValues: english)
        #expect(request.assetSetUsages == code.recovery.assetSetUsages)
        #expect(request.usageAliasCandidates.isEmpty)
        #expect(request.sources == [.catalog])
    }

    /// A row saved on another build keeps its aliases, but the model names it
    /// gives directly are not sent: they may have changed since.
    @Test func rowsSavedOnAnotherBuildKeepOnlyTheirAliases() {
        let byName = AppleIntelligenceSavedSubscription(
            name: "explicit-code", usageAliases: [:],
            assetSetUsages: [code.name: ["code.renamed_v9.base": "ENABLED"]])
        let mixed = AppleIntelligenceSavedSubscription(
            name: "mixed",
            usageAliases: ["com.apple.modelcatalog.migration.18.2": "request-resources-key-codelm_small_v3"],
            assetSetUsages: [code.name: ["code.renamed_v9.tokenizer": "ENABLED"]])
        let request = Planner.plan(
            for: code, snapshot: snapshot(["code.small_v3.base"], rows: [byName, mixed], build: "26B123"), live: [],
            table: table, osBuild: "26C5035r", languageValues: english)
        #expect(request.usageAliasCandidates == [
            "com.apple.modelcatalog.migration.18.2": ["request-resources-key-codelm_small_v3"],
        ])
        #expect(request.sources == [.appleSubscription("mixed"), .catalog])
        let sent = request.assetSetUsages[code.name] ?? [:]
        #expect(sent["code.renamed_v9.base"] == nil)
        #expect(sent["code.renamed_v9.tokenizer"] == nil)

        // On the build it was saved on, the row goes whole.
        let same = Planner.plan(
            for: code, snapshot: snapshot(["code.renamed_v9.base"], rows: [byName], build: "26B123"), live: [],
            table: table, osBuild: "26B123", languageValues: english)
        #expect(same.assetSetUsages == [code.name: ["code.renamed_v9.base": "ENABLED"]])
        #expect(same.sources == [.appleSubscription("explicit-code")])
    }

    /// A picked row brings only what feeds this set: its aliases that name
    /// the set's models, and the models it names in the set. Its other
    /// aliases and other sets' models stay out of this set's subscription.
    @Test func aPickedRowBringsOnlyWhatFeedsTheSet() {
        let wide = AppleIntelligenceSavedSubscription(
            name: "wide",
            usageAliases: ["com.apple.Settings.AppleIntelligence": "language_en", "GenerativeEdit.CleanUp": "language_en"],
            assetSetUsages: [core.name: ["m.extra": "ENABLED"], cleanUp.name: ["c.other": "ENABLED"]])
        let request = Planner.plan(
            for: core, snapshot: snapshot(coreModels + ["m.extra"], rows: [wide]), live: [],
            table: table, osBuild: "26A428", languageValues: english)
        #expect(request.usageAliasCandidates == ["com.apple.Settings.AppleIntelligence": ["language_en"]])
        #expect(request.assetSetUsages == [core.name: ["m.extra": "ENABLED"]])
        #expect(request.sources == [.appleSubscription("wide")])
    }

    /// On another build, a live row wins the name over the saved one, which
    /// would bring only its aliases. Here the saved row named a model by
    /// name and today's row asks through the migration alias.
    @Test func onAnotherBuildTheLiveRowWinsTheName() {
        let saved = AppleIntelligenceSavedSubscription(
            name: "apple-code", usageAliases: [:], assetSetUsages: [code.name: ["code.old.base": "ENABLED"]])
        let today = AppleIntelligenceSavedSubscription(
            name: "apple-code",
            usageAliases: ["com.apple.modelcatalog.migration.18.2": "request-resources-key-codelm_small_v3"],
            assetSetUsages: [:])
        let request = Planner.plan(
            for: code, snapshot: snapshot(["code.old.base"], rows: [saved], build: "26B123"), live: [today],
            table: table, osBuild: "26C5035r", languageValues: english)
        #expect(request.usageAliasCandidates == [
            "com.apple.modelcatalog.migration.18.2": ["request-resources-key-codelm_small_v3"],
        ])
        #expect(request.sources.first == .appleSubscription("apple-code"))
        #expect(request.assetSetUsages[code.name]?["code.old.base"] == nil)
    }

    /// A copied row's language alias asks in today's Siri language first,
    /// then in the value the row was saved with (#179).
    @Test func aCopiedLanguageAliasAsksInTodaysSiriLanguageFirst() {
        let chinese = AppleIntelligenceAliasLanguage.values(siriLanguage: "zh-TW")
        let request = Planner.plan(
            for: core, snapshot: snapshot(coreModels, rows: [settingsRow]), live: [],
            table: table, osBuild: "26A428", languageValues: chinese)
        #expect(request.usageAliasCandidates == ["com.apple.Settings.AppleIntelligence": ["language_zh", "language_en"]])
        #expect(request.assetSetUsages.isEmpty)
        #expect(request.sources == [.appleSubscription(settingsRow.name)])
    }

    /// When today's Siri language names other models than the saved ones, the
    /// copied row still goes, with today's language first. With the live row
    /// System Settings made after the switch, the two agree and both count.
    @Test func aCopiedRowFollowsTodaysLanguageWhenItsModelsDiffer() {
        var table = AppleIntelligenceAliasTable()
        table.add(alias: "com.apple.Settings.AppleIntelligence", values: [
            "language_en": [core.name: ["m.en.base", "m.en.adapter"]],
            "language_zh": [core.name: ["m.zh.base", "m.zh.adapter"]],
        ], deprecated: false)
        let chinese = AppleIntelligenceAliasLanguage.values(siriLanguage: "zh-TW")
        let saved = snapshot(["m.en.adapter", "m.en.base"], rows: [settingsRow])

        let alone = Planner.plan(for: core, snapshot: saved, live: [], table: table, osBuild: "26A428", languageValues: chinese)
        #expect(alone.usageAliasCandidates == ["com.apple.Settings.AppleIntelligence": ["language_zh", "language_en"]])
        // The worker sends language_zh, which asks for the Chinese models.
        // The saved English ones are left out on purpose, and the request
        // says so rather than count them as covered.
        #expect(table.models(alias: "com.apple.Settings.AppleIntelligence", value: "language_zh", set: core.name)
            == ["m.zh.base", "m.zh.adapter"])
        #expect(alone.assetSetUsages.isEmpty)
        #expect(alone.sources == [.appleSubscription(settingsRow.name), .otherLanguage(2)])

        let today = AppleIntelligenceSavedSubscription(
            name: "com.apple.Settings.AppleIntelligence_language_zh",
            usageAliases: ["com.apple.Settings.AppleIntelligence": "language_zh"], assetSetUsages: [:])
        let withLive = Planner.plan(for: core, snapshot: saved, live: [today], table: table, osBuild: "26A428", languageValues: chinese)
        #expect(withLive.usageAliasCandidates == ["com.apple.Settings.AppleIntelligence": ["language_zh", "language_en"]])
        #expect(withLive.assetSetUsages.isEmpty)
        #expect(withLive.sources.last == .otherLanguage(2))

        // No row at all: the table's alias is picked the same way.
        let fromTable = Planner.plan(
            for: core, snapshot: snapshot(["m.en.adapter", "m.en.base"]), live: [], table: table,
            osBuild: "26A428", languageValues: chinese)
        #expect(fromTable.usageAliasCandidates == ["com.apple.Settings.AppleIntelligence": ["language_zh", "language_en"]])
        #expect(fromTable.assetSetUsages.isEmpty)
        #expect(fromTable.sources == [.alias("com.apple.Settings.AppleIntelligence"), .otherLanguage(2)])

        // A saved model no language value names still goes by name.
        let extra = Planner.plan(
            for: core, snapshot: snapshot(["m.en.base", "m.direct"], rows: [settingsRow]), live: [], table: table,
            osBuild: "26A428", languageValues: chinese)
        #expect(extra.assetSetUsages == [core.name: ["m.direct": "ENABLED"]])
        #expect(extra.sources == [.appleSubscription(settingsRow.name), .byName(1), .otherLanguage(1)])
    }

    /// Two rows set one alias to different values, so only one can go. What
    /// the other alone covered is asked for by name, even with no snapshot.
    @Test func whatAClashingRowCoveredGoesByName() {
        var table = self.table
        table.add(alias: "Test.Clash", values: ["v1": [core.name: ["m.one"]], "v2": [core.name: ["m.two"]]], deprecated: false)
        let first = AppleIntelligenceSavedSubscription(name: "a", usageAliases: ["Test.Clash": "v1"], assetSetUsages: [:])
        let second = AppleIntelligenceSavedSubscription(name: "b", usageAliases: ["Test.Clash": "v2"], assetSetUsages: [:])
        let request = Planner.plan(
            for: core, snapshot: nil, live: [first, second], table: table, osBuild: "26A428", languageValues: english)
        #expect(request.usageAliasCandidates["Test.Clash"] == ["v1"])
        #expect(request.assetSetUsages == [core.name: ["m.two": "ENABLED"]])
        #expect(request.sources.contains(.byName(1)))
    }

    /// No snapshot, as after a removal by an older Purge: Apple's rows for
    /// the set, then pared's aliases where macOS still knows them.
    @Test func withoutASnapshotApplesRowsComeFirst() {
        let request = Planner.plan(
            for: visual, snapshot: nil, live: [settingsRow, emojiRow],
            table: table, osBuild: "26A428", languageValues: english)
        // 27.2 has no GenerativePlayground alias, and this table doesn't either.
        #expect(request.usageAliasCandidates == ["VisualGeneration.KeyboardEmojiGenerator": ["language_en"]])
        #expect(request.sources == [.appleSubscription(emojiRow.name)])
    }

    /// With no table and no snapshot from this build, the request is pared's
    /// copy, exactly as before #387.
    @Test func withNothingFromTheMacItIsParedsCopy() {
        for set in catalog {
            let request = Planner.plan(for: set, snapshot: nil, live: [], table: nil, osBuild: "26A428", languageValues: english)
            #expect(request.usageAliasCandidates == set.recovery.usageAliasCandidates(languageValues: english))
            #expect(request.assetSetUsages == set.recovery.assetSetUsages)
            #expect(request.sources == [.catalog])
        }
        let byName = Planner.plan(
            for: cleanUp, snapshot: snapshot(["c.cleanup"]), live: [], table: nil, osBuild: "26A428", languageValues: english)
        #expect(byName.assetSetUsages == [cleanUp.name: ["c.cleanup": "ENABLED"]])
        #expect(byName.usageAliasCandidates.isEmpty)
    }

    /// An empty table entry for a set, as when Apple renames everything,
    /// falls back to pared's copy rather than send an empty subscription.
    @Test func anEmptyResultFallsBackToPareds() {
        let request = Planner.plan(
            for: catalog[4], snapshot: nil, live: [], table: AppleIntelligenceAliasTable(),
            osBuild: "26A428", languageValues: english)
        #expect(request.sources == [.catalog])
        #expect(request.usageAliasCandidates == ["spatialPhotos.relive.main": ["default"]])
    }

    /// A snapshot keeps the set's models and only the rows that feed it.
    @Test func snapshotKeepsOnlyRowsThatFeedTheSet() {
        let reading = AppleIntelligenceSetReading(
            set: cleanUp, recordsOnDisk: 1, eliminating: 0, latestBytes: 1, folder: .holdsFiles,
            specifiers: ["c.cleanup"])
        let snap = Planner.snapshot(of: reading, subscriptions: [settingsRow, emojiRow], table: table, osBuild: "26A428", at: Date())
        #expect(snap.specifiers == ["c.cleanup"])
        #expect(snap.subscriptions.isEmpty)

        let core = AppleIntelligenceSetReading(
            set: self.core, recordsOnDisk: 3, eliminating: 0, latestBytes: 1, folder: .holdsFiles, specifiers: coreModels)
        let coreSnap = Planner.snapshot(of: core, subscriptions: [settingsRow, emojiRow, codeRow], table: table, osBuild: "26A428", at: Date())
        #expect(coreSnap.subscriptions.map(\.name) == [settingsRow.name, emojiRow.name])
    }

    /// Names read off disk are saved only when the set's asset plist says
    /// what macOS calls them. Otherwise Download Again plans without them.
    @Test func noNamesAreSavedWithoutTheAssetPlists() {
        let reading = AppleIntelligenceSetReading(
            set: cleanUp, recordsOnDisk: 1, eliminating: 0, latestBytes: 1, folder: .holdsFiles,
            specifiers: ["c.cleanup.on-disk"])
        var unmapped = table
        unmapped.assetNames = [:]
        for snapshotTable in [nil, unmapped] as [AppleIntelligenceAliasTable?] {
            let snap = Planner.snapshot(of: reading, subscriptions: [], table: snapshotTable, osBuild: "26A428", at: Date())
            #expect(snap.specifiers.isEmpty)
            let request = Planner.plan(for: cleanUp, snapshot: snap, live: [], table: snapshotTable,
                                       osBuild: "26A428", languageValues: english)
            #expect(request.assetSetUsages[cleanUp.name]?["c.cleanup.on-disk"] == nil)
        }
    }

    /// A row's model that isn't ENABLED is never sent, whichever row comes first.
    @Test func onlyEnabledModelsAreCopiedFromARow() {
        let off = AppleIntelligenceSavedSubscription(
            name: "off", usageAliases: [:], assetSetUsages: [cleanUp.name: ["c.cleanup": "DISABLED", "c.other": "ENABLED"]])
        let on = AppleIntelligenceSavedSubscription(
            name: "on", usageAliases: [:], assetSetUsages: [cleanUp.name: ["c.cleanup": "ENABLED"]])
        for rows in [[off, on], [on, off]] {
            let snap = AppleIntelligenceSetSnapshot(osBuild: "26A428", savedAt: Date(),
                                                    specifiers: ["c.cleanup", "c.other"], subscriptions: rows)
            let request = Planner.plan(for: cleanUp, snapshot: snap, live: [], table: table,
                                       osBuild: "26A428", languageValues: english)
            #expect(request.assetSetUsages[cleanUp.name]?.values.allSatisfy { $0 == "ENABLED" } == true)
        }
    }

    /// The flagged values are never picked to cover saved models.
    @Test func flaggedValuesAreNeverPicked() {
        var flagged = table
        flagged.add(alias: "GenerativeEdit.CleanUp", values: [
            "language_en_useDefault_false": [cleanUp.name: ["c.cleanup", "c.extra"]],
            "isIFPEnabled_true": [cleanUp.name: ["c.cleanup", "c.extra"]],
        ], deprecated: false)
        let snap = AppleIntelligenceSetSnapshot(osBuild: "26A428", savedAt: Date(),
                                                specifiers: ["c.cleanup", "c.extra"], subscriptions: [])
        let request = Planner.plan(for: cleanUp, snapshot: snap, live: [], table: flagged,
                                   osBuild: "26A428", languageValues: english)
        let sent = request.usageAliasCandidates.values.flatMap { $0 }
        #expect(!sent.contains { AppleIntelligenceAliasLanguage.isNeverSent($0) })
        #expect(request.assetSetUsages[cleanUp.name]?["c.extra"] == "ENABLED")
    }
}
