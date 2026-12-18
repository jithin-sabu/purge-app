import Foundation
import Testing
@testable import Purge

@Suite("Apple Intelligence model records are read from Apple's own files")
struct AppleIntelligenceModelReaderTests {
    /// Record names as seen on macOS 26.6 and 27.0.
    @Test func recordNamesYieldTypeSpecifierAndVersion() {
        let quinn = AppleIntelligenceModelReader.identity(fromFileName:
            "AutoAssetDescriptors_Entry_com.apple.MobileAsset.UAF.Siri.TextToSpeech_com.apple.siri.tts.voice.en_US.quinn.neural.premium_1219.0.0.13.202389_0.state")
        #expect(quinn?.type == "com.apple.MobileAsset.UAF.Siri.TextToSpeech")
        #expect(quinn?.specifier == "com.apple.siri.tts.voice.en_US.quinn.neural.premium")
        #expect(quinn?.version == "1219.0.0.13.202389")

        let code = AppleIntelligenceModelReader.identity(fromFileName:
            "AutoAssetDescriptors_Entry_com.apple.MobileAsset.UAF.FM.CodeLM_com.apple.fm.code.generate_small_v1.base_600.0.81600.13.202072_0.state")
        #expect(code?.specifier == "com.apple.fm.code.generate_small_v1.base")
        #expect(code?.version == "600.0.81600.13.202072")

        #expect(AppleIntelligenceModelReader.identity(fromFileName: "AutoAssetDescriptors_Config.state") == nil)
        #expect(AppleIntelligenceModelReader.identity(fromFileName: "AutoAssetLocker_Entry_x_y_1_0.state") == nil)
    }

    /// The app's half of the rule that a release is never sent with an empty
    /// list, which macOS reads as every asset on the Mac: each request names one
    /// catalog set, so every name has to be a real, distinct one. Types carry no
    /// underscore, or record names would split in the wrong place.
    @Test func everyCatalogSetHasADistinctNameAndAUAFType() {
        let sets = AppleIntelligenceCatalog.sets
        #expect(sets.count == 5)
        #expect(sets.allSatisfy { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty })
        #expect(Set(sets.map(\.name)).count == sets.count)
        #expect(sets.allSatisfy { $0.assetType.hasPrefix("com.apple.MobileAsset.UAF.") && !$0.assetType.contains("_") })
    }

    @Test func versionsCompareNumerically() {
        #expect(AppleIntelligenceModelReader.versionIsOrdered("600.0.81600.13.202072,0", before: "600.0.81600.13.202073,0"))
        #expect(AppleIntelligenceModelReader.versionIsOrdered("9.0", before: "10.0"))
        #expect(!AppleIntelligenceModelReader.versionIsOrdered("10.0", before: "9.0"))
    }

    /// The descriptor is a keyed archive inside the record; its fields are read
    /// by key after the archive's references are followed.
    @Test func wrappedDescriptorIsRead() throws {
        let descriptor: NSDictionary = [
            "downloadedFilesystemBytes": 7_000_000_000,
            "isOnFilesystem": true,
            "assetID": "08374e7f4e45f0b786eb612f47e598686761c644",
            "secureOperationEliminating": false,
            "metadata": ["_UnarchivedSize": 7_000_000_000] as NSDictionary,
        ]
        let blob = try NSKeyedArchiver.archivedData(withRootObject: descriptor, requiringSecureCoding: false)
        let wrapper: [String: Any] = [
            "SUCorePersistedStatePolicyFields": ["entryStatus": "LOADED"],
            "SUCorePersistedStatePolicySecureCodedObjectsFields": ["assetDescriptor": blob],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: wrapper, format: .binary, options: 0)
        let record = AppleIntelligenceModelReader.record(
            identity: ("com.apple.MobileAsset.UAF.FM.GenerativeModels", "com.apple.fm.language.base", "1.2.3"), data: data)
        #expect(record.bytes == 7_000_000_000)
        #expect(record.isOnFilesystem == true)
        #expect(record.assetID == "08374e7f4e45f0b786eb612f47e598686761c644")
        #expect(!record.isEliminating)
    }

    @Test func unreadableDescriptorHasNoSizeAndCountsAsAbsent() {
        let record = AppleIntelligenceModelReader.record(
            identity: ("com.apple.MobileAsset.UAF.FM.Visual", "x", "1"), data: Data("not a plist".utf8))
        #expect(record.bytes == nil)
        #expect(record.isOnFilesystem == false)
        #expect(record.assetID == nil)
    }

    private func record(_ specifier: String, _ version: String, _ bytes: Int64?, id: String?,
                        onDisk: Bool? = true, eliminating: Bool = false) -> AppleIntelligenceModelReader.Record {
        AppleIntelligenceModelReader.Record(
            assetType: "com.apple.MobileAsset.UAF.FM.Visual", specifier: specifier, version: version,
            assetID: id, bytes: bytes, isOnFilesystem: onDisk, isEliminating: eliminating)
    }

    /// An asset id in MobileAsset's shape: 40 hex characters.
    private func id(_ seed: Int) -> String { String(format: "%040x", seed) }

    private var visual: AppleIntelligenceModelSet {
        AppleIntelligenceCatalog.sets.first { $0.name == "com.apple.MobileAsset.UAF.FM.Visual" }!
    }

    /// A root with no asset folders, so a Mac with the models installed reads
    /// the same as CI.
    private let noAssets = FileManager.default.temporaryDirectory.appendingPathComponent("purge-assets-\(UUID().uuidString)").path

    /// A throwaway root laid out like /System/Library/AssetsV2, holding an
    /// asset folder for each id given.
    private func assetsRoot(holding ids: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("purge-assets-\(UUID().uuidString)")
        let purpose = root.appendingPathComponent(visual.folderName).appendingPathComponent("purpose_auto")
        try FileManager.default.createDirectory(at: purpose, withIntermediateDirectories: true)
        for id in ids {
            try FileManager.default.createDirectory(at: purpose.appendingPathComponent(id + ".asset"), withIntermediateDirectories: false)
        }
        return root
    }

    /// Several versions of one model can be on the filesystem at once; only the
    /// newest counts, or a removal is promised more than it frees.
    @Test func onlyTheNewestVersionOfEachModelIsCounted() throws {
        let root = try assetsRoot(holding: [id(1), id(2), id(3), id(4), id(5)])
        defer { try? FileManager.default.removeItem(at: root) }
        let reading = AppleIntelligenceModelReader.measure(visual, records: [
            record("model.a", "1.0,0", 100, id: id(1)), record("model.a", "2.0,0", 150, id: id(2)),
            record("model.b", "1.0,0", 20, id: id(3)),
            record("model.c", "1.0,0", 999, id: id(4), onDisk: false), record("model.d", "1.0,0", 5, id: id(5), eliminating: true),
        ], root: root.path)
        #expect(reading.latestBytes == 175)
        #expect(reading.recordsOnDisk == 4)
        #expect(reading.eliminating == 1)
    }

    @Test func aRecordWithoutASizeMakesTheSetUnknownNotZero() throws {
        let root = try assetsRoot(holding: [id(1)])
        defer { try? FileManager.default.removeItem(at: root) }
        let reading = AppleIntelligenceModelReader.measure(visual, records: [record("model.a", "1.0,0", nil, id: id(1))], root: root.path)
        #expect(reading.latestBytes == nil)
        #expect(reading.recordsOnDisk == 1)
        let empty = AppleIntelligenceModelReader.measure(visual, records: [], root: noAssets)
        #expect(empty.latestBytes == 0)
    }

    /// A Mac that went through several betas keeps records for versions macOS
    /// has purged, often under a specifier a later beta renamed, so "newest per
    /// specifier" keeps them too. Their sizes made 127 GB out of 7.5 GB (#305).
    /// Only records whose asset folder is there count.
    @Test func recordsLeftFromOlderPurgedVersionsAreNotCounted() throws {
        let root = try assetsRoot(holding: [id(3), id(4)])
        defer { try? FileManager.default.removeItem(at: root) }
        let reading = AppleIntelligenceModelReader.measure(visual, records: [
            record("com.apple.fm.code.generate_small_v1.base", "600.0.81600.13.202072,0", 8_000_000_000, id: id(1)),
            record("com.apple.fm.code.generate_small_v2.base", "700.0.1,0", 8_000_000_000, id: id(2)),
            record("com.apple.fm.code.generate_small_v3.base", "1.6.81607.13.204870,0", 2_000_000_000, id: id(3)),
            record("com.apple.fm.code.generate_small_v3.tokenizer", "1.6.81607.13.204870,0", 1_000_000, id: id(4)),
        ], root: root.path)
        #expect(reading.latestBytes == 2_001_000_000)
        #expect(reading.recordsOnDisk == 2)
        #expect(reading.isPresent)
    }

    /// Once every model's folder is gone, leftover records don't make the set
    /// look present, so a removal that worked reads as one.
    @Test func aSetWhoseFoldersAreAllGoneIsAbsent() throws {
        let root = try assetsRoot(holding: [])
        defer { try? FileManager.default.removeItem(at: root) }
        let reading = AppleIntelligenceModelReader.measure(visual, records: [
            record("model.a", "1.0,0", 100, id: id(1)), record("model.b", "1.0,0", 50, id: id(2), onDisk: nil),
        ], root: root.path)
        #expect(reading.latestBytes == 0)
        #expect(reading.recordsOnDisk == 0)
        #expect(!reading.isPresent)
    }

    /// A descriptor with no isOnFilesystem key used to count as on disk. Now
    /// the folder decides.
    @Test func aRecordWithNoOnDiskFlagCountsOnlyWithItsFolder() throws {
        let root = try assetsRoot(holding: [id(1)])
        defer { try? FileManager.default.removeItem(at: root) }
        let reading = AppleIntelligenceModelReader.measure(visual, records: [
            record("model.a", "1.0,0", 100, id: id(1), onDisk: nil), record("model.b", "1.0,0", 50, id: id(2), onDisk: nil),
        ], root: root.path)
        #expect(reading.latestBytes == 100)
        #expect(reading.recordsOnDisk == 1)
    }

    /// When a folder can't be checked the size is unknown and the set stays
    /// present: never 0, so a removal isn't reported done on a guess.
    @Test func aFolderThatCantBeCheckedMakesTheSizeUnknown() throws {
        let root = try assetsRoot(holding: [id(1)])
        let purpose = root.appendingPathComponent(visual.folderName).appendingPathComponent("purpose_auto")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: purpose.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: purpose.path)
            try? FileManager.default.removeItem(at: root)
        }
        let unchecked = record("model.a", "1.0,0", 100, id: id(1))
        #expect(AppleIntelligenceModelReader.assetState(unchecked, root: root.path) == .unknown)
        let reading = AppleIntelligenceModelReader.measure(visual, records: [unchecked], root: root.path)
        #expect(reading.latestBytes == nil)
        #expect(reading.isPresent)
    }

    /// A record's id goes into a path, so only MobileAsset's 40 hex characters
    /// are taken. Anything else can't be checked.
    @Test func anIdThatIsNotFortyHexCharactersIsNeverLookedUp() throws {
        let root = try assetsRoot(holding: [id(1)])
        defer { try? FileManager.default.removeItem(at: root) }
        for bad in ["../../" + id(1).dropFirst(6), id(1) + "/..", String(id(1).dropLast()), "", String(repeating: "g", count: 40)] {
            let descriptor: NSDictionary = ["isOnFilesystem": true, "assetID": bad, "downloadedFilesystemBytes": 1]
            let blob = try NSKeyedArchiver.archivedData(withRootObject: descriptor, requiringSecureCoding: false)
            let data = try PropertyListSerialization.data(
                fromPropertyList: ["SUCorePersistedStatePolicySecureCodedObjectsFields": ["assetDescriptor": blob]],
                format: .binary, options: 0)
            let parsed = AppleIntelligenceModelReader.record(identity: (visual.assetType, "model.a", "1.0,0"), data: data)
            #expect(parsed.assetID == nil)
            #expect(AppleIntelligenceModelReader.assetState(parsed, root: root.path) == .unknown)
        }
    }

    /// Two records for one asset are one set of files.
    @Test func twoRecordsForOneAssetCountOnce() throws {
        let root = try assetsRoot(holding: [id(1)])
        defer { try? FileManager.default.removeItem(at: root) }
        let reading = AppleIntelligenceModelReader.measure(visual, records: [
            record("model.a", "1.0,0", 100, id: id(1)), record("model.a.renamed", "1.0,0", 100, id: id(1)),
        ], root: root.path)
        #expect(reading.latestBytes == 100)
        #expect(reading.recordsOnDisk == 1)
    }

    /// Which record for an asset counts doesn't depend on the order the
    /// records were read in. Same version, different sizes: unknown.
    @Test func theNewerRecordForOneAssetCountsInEitherOrder() throws {
        let root = try assetsRoot(holding: [id(1)])
        defer { try? FileManager.default.removeItem(at: root) }
        let old = record("model.a", "1.0,0", 100, id: id(1)), new = record("model.a", "2.0,0", 150, id: id(1))
        for records in [[old, new], [new, old]] {
            let reading = AppleIntelligenceModelReader.measure(visual, records: records, root: root.path)
            #expect(reading.latestBytes == 150)
            #expect(reading.recordsOnDisk == 1)
        }
        let other = record("model.a", "1.0,0", 120, id: id(1))
        let reading = AppleIntelligenceModelReader.measure(visual, records: [old, other], root: root.path)
        #expect(reading.latestBytes == nil)
        #expect(reading.recordsOnDisk == 1)
    }

    /// Two records for one asset that can't be checked still count once, so a
    /// recount never looks like a download arriving.
    @Test func twoRecordsForOneUncheckedAssetCountOnce() throws {
        let root = try assetsRoot(holding: [id(1)])
        let purpose = root.appendingPathComponent(visual.folderName).appendingPathComponent("purpose_auto")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: purpose.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: purpose.path)
            try? FileManager.default.removeItem(at: root)
        }
        let reading = AppleIntelligenceModelReader.measure(visual, records: [
            record("model.a", "1.0,0", 100, id: id(1)), record("model.a.renamed", "1.0,0", 100, id: id(1)),
        ], root: root.path)
        #expect(reading.recordsOnDisk == 1)
        #expect(reading.latestBytes == nil)
        #expect(reading.isPresent)
    }

    /// When the set's own folder can't be read, a missing asset path proves
    /// nothing: the files may sit in a layout Purge doesn't know. The set stays
    /// present, so a Remove is never reported done on a guess.
    @Test func aMissingPathIsNotBelievedWhileTheSetFolderCantBeRead() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("purge-assets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // A link to nowhere: lstat reads it, but its entries can't be counted.
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent(visual.folderName).path, withDestinationPath: root.path + "/nowhere")
        let unread = record("model.a", "1.0,0", 100, id: id(1))
        #expect(AppleIntelligenceModelReader.assetState(unread, root: root.path) == .missing)
        #expect(AppleIntelligenceModelReader.folderState(visual.assetType, root: root.path) == .unknown)
        let reading = AppleIntelligenceModelReader.measure(visual, records: [unread], root: root.path)
        #expect(reading.isPresent)
        #expect(reading.recordsOnDisk == 1)
        #expect(reading.latestBytes == nil)
    }

    @Test func aPartialSumIsNeverShownAsTheWhole() {
        let known = AppleIntelligenceSetReading(set: visual, recordsOnDisk: 1, eliminating: 0, latestBytes: 10, folder: .holdsFiles)
        let unknown = AppleIntelligenceSetReading(set: AppleIntelligenceCatalog.sets[0], recordsOnDisk: 1, eliminating: 0, latestBytes: nil, folder: .holdsFiles)
        let gone = AppleIntelligenceSetReading(set: AppleIntelligenceCatalog.sets[2], recordsOnDisk: 0, eliminating: 0, latestBytes: nil, folder: .empty)
        #expect(AppleIntelligenceReading(sets: [known, gone], readAt: Date()).latestBytes == 10)
        #expect(AppleIntelligenceReading(sets: [known, unknown], readAt: Date()).latestBytes == nil)
        #expect(!gone.isPresent)
    }
}

@Suite("The download block is a profile the user can remove")
struct AppleIntelligenceDownloadBlockTests {
    @Test func theProfileBlocksEachTypeAndNothingElse() throws {
        let types = AppleIntelligenceCatalog.sets.map(\.assetType)
        let plist = try PropertyListSerialization.propertyList(
            from: AppleIntelligenceDownloadBlock.profileData(blocking: types), format: nil) as? [String: Any]
        let payloads = plist?["PayloadContent"] as? [[String: Any]] ?? []
        #expect(payloads.count == 1)
        #expect(payloads.first?["PayloadType"] as? String == "com.apple.ManagedClient.preferences")
        let content = payloads.first?["PayloadContent"] as? [String: Any]
        let forced = (content?[AppleIntelligenceDownloadBlock.domain] as? [String: Any])?["Forced"] as? [[String: Any]]
        let settings = forced?.first?["mcx_preference_settings"] as? [String: String] ?? [:]
        #expect(settings.count == types.count)
        #expect(settings.values.allSatisfy { $0 == AppleIntelligenceDownloadBlock.blockedURL })
        #expect(settings.keys.allSatisfy { $0.hasPrefix(AppleIntelligenceDownloadBlock.keyPrefix) })
        // The System Settings steps quote this name, so the profile must carry it.
        #expect(plist?["PayloadDisplayName"] as? String == AppleIntelligenceDownloadBlock.profileDisplayName)
        #expect(plist?["PayloadRemovalDisallowed"] as? Bool == false)
    }

    @Test func payloadIdentifiersAreStableAndDistinct() {
        #expect(AppleIntelligenceDownloadBlock.stableUUID("a") == AppleIntelligenceDownloadBlock.stableUUID("a"))
        #expect(AppleIntelligenceDownloadBlock.stableUUID("a") != AppleIntelligenceDownloadBlock.stableUUID("b"))
        #expect(UUID(uuidString: AppleIntelligenceDownloadBlock.stableUUID("io.getpurge")) != nil)
    }

    @Test func aNewProfileKeepsTheBlocksAlreadyInForce() {
        // Sets removed earlier stay blocked when a later removal rewrites the profile.
        let kept = AppleIntelligenceDownloadBlock.typesToBlock(
            installed: ["com.apple.MobileAsset.UAF.FM.Visual", "com.apple.MobileAsset.UAF.FM.GenerativeModels"],
            adding: ["com.apple.MobileAsset.UAF.Siri.Understanding", "com.apple.MobileAsset.UAF.FM.Visual"])
        #expect(kept == [
            "com.apple.MobileAsset.UAF.FM.GenerativeModels",
            "com.apple.MobileAsset.UAF.FM.Visual",
            "com.apple.MobileAsset.UAF.Siri.Understanding",
        ])
        #expect(AppleIntelligenceDownloadBlock.typesToBlock(installed: [], adding: ["a"]) == ["a"])
    }

    /// The profile goes to a folder of Purge's own, not Downloads, and the
    /// write replaces a link at the path instead of following it (#179).
    @Test func theProfileIsWrittenInPurgesOwnFolderAndNeverThroughALink() throws {
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
        #expect(AppleIntelligenceDownloadBlock.profileDirectoryURL.standardizedFileURL.path.hasPrefix(temporary))
        #expect(!AppleIntelligenceDownloadBlock.profileDirectoryURL.path.contains("/Downloads"))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("purge-ai-profile-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let elsewhere = folder.appendingPathComponent("elsewhere.txt")
        try Data("keep me".utf8).write(to: elsewhere)
        let path = folder.appendingPathComponent(AppleIntelligenceDownloadBlock.profileFileName)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: elsewhere)

        let data = try AppleIntelligenceDownloadBlock.profileData(blocking: ["com.apple.MobileAsset.UAF.FM.Visual"])
        let written = try AppleIntelligenceDownloadBlock.writeProfile(data, in: folder)
        #expect(written == path)
        #expect(try Data(contentsOf: elsewhere) == Data("keep me".utf8))
        let type = try FileManager.default.attributesOfItem(atPath: path.path)[.type] as? FileAttributeType
        #expect(type == .typeRegular)
        #expect(try Data(contentsOf: path) == data)
    }

    /// The delete after the wait takes Purge's own file and nothing that
    /// replaced it: not a folder, and not a link to something else.
    @Test func onlyARegularFileAtTheProfilePathIsRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("purge-ai-remove-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent(AppleIntelligenceDownloadBlock.profileFileName)

        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        try Data("inside".utf8).write(to: path.appendingPathComponent("inside.txt"))
        AppleIntelligenceDownloadBlock.removeProfile(at: path)
        #expect(FileManager.default.fileExists(atPath: path.appendingPathComponent("inside.txt").path))
        try FileManager.default.removeItem(at: path)

        let elsewhere = folder.appendingPathComponent("elsewhere.txt")
        try Data("keep me".utf8).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: elsewhere)
        AppleIntelligenceDownloadBlock.removeProfile(at: path)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) != nil)
        try FileManager.default.removeItem(at: path)

        try Data("profile".utf8).write(to: path)
        AppleIntelligenceDownloadBlock.removeProfile(at: path)
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    /// Only keys with Purge's URL count; another profile's redirect is not Purge's.
    @Test func installedBlocksComeFromTheManagedPreferences() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("purge-ai-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: file) }
        let managed: [String: Any] = [
            "DownloadServerBaseURLOverride-com.apple.MobileAsset.UAF.FM.Visual": AppleIntelligenceDownloadBlock.blockedURL,
            "DownloadServerBaseURLOverride-com.apple.MobileAsset.Other": "https://example.com/",
            "Unrelated": true,
        ]
        try PropertyListSerialization.data(fromPropertyList: managed, format: .xml, options: 0).write(to: file)
        #expect(AppleIntelligenceDownloadBlock.installedBlocks(path: file.path) == ["com.apple.MobileAsset.UAF.FM.Visual"])
        #expect(AppleIntelligenceDownloadBlock.installedBlocks(path: file.path + ".missing") == [])
    }

    /// A profile an earlier version installed still counts as Purge's block, so
    /// Download Again still waits for it to go, and it is the only one marked
    /// outdated (#570).
    @Test func earlierProfilesCountAsBlocksAndAsOutdated() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("purge-ai-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: file) }
        let earlier = try #require(AppleIntelligenceDownloadBlock.earlierBlockedURLs.first)
        let managed: [String: Any] = [
            "DownloadServerBaseURLOverride-com.apple.MobileAsset.UAF.FM.Visual": AppleIntelligenceDownloadBlock.blockedURL,
            "DownloadServerBaseURLOverride-com.apple.MobileAsset.UAF.FM.CodeLM": earlier,
            "DownloadServerBaseURLOverride-com.apple.MobileAsset.Other": "https://example.com/",
        ]
        try PropertyListSerialization.data(fromPropertyList: managed, format: .xml, options: 0).write(to: file)
        #expect(AppleIntelligenceDownloadBlock.installedBlocks(path: file.path)
            == ["com.apple.MobileAsset.UAF.FM.CodeLM", "com.apple.MobileAsset.UAF.FM.Visual"])
        #expect(AppleIntelligenceDownloadBlock.outdatedBlocks(path: file.path) == ["com.apple.MobileAsset.UAF.FM.CodeLM"])
        #expect(AppleIntelligenceDownloadBlock.outdatedBlocks(path: file.path + ".missing") == [])
        // One read gives both lists, so they always describe the same profile.
        #expect(AppleIntelligenceDownloadBlock.blocks(path: file.path) == AppleIntelligenceBlocks(
            current: ["com.apple.MobileAsset.UAF.FM.Visual"], outdated: ["com.apple.MobileAsset.UAF.FM.CodeLM"]))
        #expect(AppleIntelligenceDownloadBlock.blocks(path: file.path + ".missing") == AppleIntelligenceBlocks())
        // A file that is there but can't be parsed proves nothing: not that no
        // profile is in force.
        try Data("not a property list".utf8).write(to: file)
        #expect(AppleIntelligenceDownloadBlock.blocks(path: file.path) == AppleIntelligenceBlocks(isReadable: false))
    }

    /// A preferences file in a folder Purge can't search is not "no profile":
    /// `fileExists` would answer false for it, as for a missing file (#570).
    @Test func aFileInAFolderThatCantBeSearchedIsUnreadable() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("purge-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = folder.appendingPathComponent("com.apple.MobileAsset.plist")
        let managed = ["DownloadServerBaseURLOverride-com.apple.MobileAsset.UAF.FM.Visual": AppleIntelligenceDownloadBlock.blockedURL]
        try PropertyListSerialization.data(fromPropertyList: managed, format: .xml, options: 0).write(to: file)
        #expect(AppleIntelligenceDownloadBlock.blocks(path: file.path).current == ["com.apple.MobileAsset.UAF.FM.Visual"])

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(AppleIntelligenceDownloadBlock.blocks(path: file.path) == AppleIntelligenceBlocks(isReadable: false))
        #expect(AppleIntelligenceDownloadBlock.blocks(path: folder.path + "-missing/x.plist") == AppleIntelligenceBlocks())
    }

    /// The profile Purge writes points every type at Apple's server, which
    /// refuses at once, and never at an address macOS retries for an hour per
    /// asset while a macOS update waits (#570). It must stay a valid https URL:
    /// `mobileassetd` drops one it can't parse and downloads from Apple.
    @Test func newProfilesUseTheAddressThatFailsAtOnce() throws {
        let types = AppleIntelligenceCatalog.sets.map(\.assetType)
        let data = try AppleIntelligenceDownloadBlock.profileData(blocking: types)
        let profile = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let payload = try #require((profile["PayloadContent"] as? [[String: Any]])?.first)
        let domain = try #require((payload["PayloadContent"] as? [String: Any])?["com.apple.MobileAsset"] as? [String: Any])
        let settings = try #require((domain["Forced"] as? [[String: Any]])?.first?["mcx_preference_settings"] as? [String: String])
        #expect(settings.count == types.count)
        for type in types {
            #expect(settings[AppleIntelligenceDownloadBlock.keyPrefix + type] == AppleIntelligenceDownloadBlock.blockedURL)
        }
        #expect(!AppleIntelligenceDownloadBlock.earlierBlockedURLs.contains(AppleIntelligenceDownloadBlock.blockedURL))
        let url = try #require(URL(string: AppleIntelligenceDownloadBlock.blockedURL))
        #expect(url.scheme == "https")
        #expect(url.host() == "updates.cdn-apple.com")
    }
}

@Suite("Other accounts are named before the models go")
struct AppleIntelligenceAccountsTests {
    @Test func dsclListingYieldsOtherHumanAccounts() {
        let listing = """
            _spotlight   89
            jithin       501
            guest        502
            root         0
            """
        #expect(AppleIntelligenceAccounts.parse(listing, currentUID: 501) == ["guest"])
        #expect(AppleIntelligenceAccounts.parse(listing, currentUID: 502) == ["jithin"])
    }

    @Test func optInFileSaysWhetherAnAccountUsesIt() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("purge-home-\(UUID().uuidString)")
        let prefs = home.appendingPathComponent("Library/Preferences")
        try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(AppleIntelligenceAccounts.usage(home: home.path) == .off)
        let file = prefs.appendingPathComponent("com.apple.CloudSubscriptionFeatures.optIn.plist")
        try PropertyListSerialization.data(fromPropertyList: ["device": true], format: .binary, options: 0).write(to: file)
        #expect(AppleIntelligenceAccounts.usage(home: home.path) == .usesAppleIntelligence)
        try PropertyListSerialization.data(fromPropertyList: ["12345": false, "opted_out_buddy": true], format: .binary, options: 0).write(to: file)
        #expect(AppleIntelligenceAccounts.usage(home: home.path) == .off)
        #expect(AppleIntelligenceAccounts.usage(home: "/nonexistent/home") == .unknown)
    }
}

@Suite("A removal of the models is recorded in history")
@MainActor
struct AppleIntelligenceHistoryTests {
    @Test func olderEntriesWithoutAKindStillDecode() throws {
        let json = """
            {"entries":[{"id":"6F1B3C2A-0000-4000-8000-000000000001","date":"2026-10-01T10:00:00Z","trigger":"manual",
            "bytesMovedToTrash":10,"deletedItems":[],"skippedItems":[]},
            {"id":"6F1B3C2A-0000-4000-8000-000000000002","date":"2026-10-02T10:00:00Z","trigger":"manual","kind":"appleIntelligenceModels",
            "bytesMovedToTrash":0,"bytesReclaimedOnVolume":5,"deletedItems":[{"path":"Core","sizeBytes":9}],"skippedItems":[]},
            {"id":"6F1B3C2A-0000-4000-8000-000000000003","date":"2026-10-03T10:00:00Z","trigger":"manual","kind":"somethingNewer",
            "bytesMovedToTrash":1,"deletedItems":[],"skippedItems":[]}]}
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(CleanupHistoryFile.self, from: Data(json.utf8))
        #expect(file.entries.count == 3)
        #expect(file.entries[0].kind == nil)
        #expect(file.entries[1].kind == .appleIntelligenceModels)
        #expect(file.entries[2].kind == nil)
    }
}
