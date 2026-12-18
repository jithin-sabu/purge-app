import Foundation
import os

/// Reads MobileAsset's persisted records to measure the Apple Intelligence
/// models, with no private API: plain reads of world-readable property lists
/// under `/System/Library/AssetsV2/persisted/AutoAssetDescriptors`.
///
/// Each record is named `AutoAssetDescriptors_Entry_<type>_<specifier>_<version>_0.state`
/// and wraps the descriptor as a keyed archive under
/// `SUCorePersistedStatePolicySecureCodedObjectsFields.assetDescriptor`, whose
/// root holds `downloadedFilesystemBytes`, `isOnFilesystem` and
/// `secureOperationEliminating`. Confirmed on macOS 26.6 and 27.0 by the spike
/// in `spikes/apple-intelligence-models`.
///
/// The byte counts are Apple's. On macOS 27 the volume gave back about half the
/// summed figure when the models went (the rest was already counted as
/// purgeable), so the app shows them as Apple's estimate and records the
/// measured delta after a removal.
///
/// A record can outlive its files. Macs that went through several betas keep
/// records for model versions macOS has since purged, often under specifiers a
/// later beta renamed, and their sizes added up to 127 GB where 7.5 GB was on
/// disk (#305). A record counts only while its asset folder,
/// `<type folder>/purpose_auto/<assetID>.asset`, exists. macOS refuses to list
/// these folders but answers for a named path.
nonisolated enum AppleIntelligenceModelReader {
    static let descriptorsRoot = "/System/Library/AssetsV2/persisted/AutoAssetDescriptors"
    static let assetsRoot = "/System/Library/AssetsV2"

    /// One parsed record: identity from the file name, figures from the archive.
    nonisolated struct Record: Equatable, Sendable {
        let assetType: String
        let specifier: String
        let version: String
        /// MobileAsset's id for the asset, which names its folder. Nil unless it
        /// is 40 hex characters, so a record can't name a path of its own.
        let assetID: String?
        let bytes: Int64?
        /// Nil when a readable descriptor has no such key; the folder decides then.
        let isOnFilesystem: Bool?
        let isEliminating: Bool
    }

    /// Whether a record's asset folder is on disk.
    nonisolated enum AssetState: Equatable, Sendable {
        case present
        case missing
        /// No usable id, or the path couldn't be checked.
        case unknown
    }

    static func read(fileManager: FileManager = .default) -> AppleIntelligenceReading {
        let records = readRecords(fileManager: fileManager)
        let sets = AppleIntelligenceCatalog.sets.map { set in
            measure(set, records: records.filter { $0.assetType == set.assetType }, fileManager: fileManager)
        }
        return AppleIntelligenceReading(sets: sets, readAt: Date())
    }

    static func readRecords(fileManager: FileManager = .default, root: String = descriptorsRoot) -> [Record] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: root) else { return [] }
        let wanted = Set(AppleIntelligenceCatalog.sets.map(\.assetType))
        var records: [Record] = []
        for name in names {
            guard let identity = identity(fromFileName: name), wanted.contains(identity.type) else { continue }
            guard let data = fileManager.contents(atPath: root + "/" + name) else { continue }
            records.append(record(identity: identity, data: data))
        }
        return records
    }

    /// Sums only records whose asset folder is on disk, each asset once and the
    /// newest version of each model. A record that can't be checked makes the
    /// size unknown and the set present, so a removal is never reported done
    /// and Download Again never asks for a set on a guess.
    static func measure(_ set: AppleIntelligenceModelSet, records: [Record],
                        fileManager: FileManager = .default, root: String = assetsRoot) -> AppleIntelligenceSetReading {
        let folder = folderState(set.assetType, root: root, fileManager: fileManager)
        var onDisk: [Record] = []
        var slot: [String: Int] = [:]
        var anyUnchecked = false
        for record in records where record.isOnFilesystem != false {
            var state = assetState(record, root: root)
            // A missing path is only believed while the set's own folder reads,
            // so a layout Purge doesn't know never makes a set look removed.
            if state == .missing, folder == .unknown { state = .unknown }
            switch state {
            case .present: break
            case .missing: continue
            case .unknown: anyUnchecked = true
            }
            guard let id = record.assetID else { onDisk.append(record); continue }
            if let index = slot[id] {
                onDisk[index] = newer(onDisk[index], record)
            } else {
                slot[id] = onDisk.count
                onDisk.append(record)
            }
        }
        var latest: [String: Record] = [:]
        for record in onDisk {
            if let known = latest[record.specifier], !versionIsOrdered(known.version, before: record.version) { continue }
            latest[record.specifier] = record
        }
        var total: Int64 = 0
        var allKnown = !anyUnchecked
        for record in latest.values {
            if let bytes = record.bytes { total += bytes } else { allKnown = false }
        }
        // No readable record but files in the folder: a size nobody knows, not zero.
        let bytes: Int64?
        if onDisk.isEmpty {
            bytes = folder == .holdsFiles ? nil : 0
        } else {
            bytes = allKnown ? total : nil
        }
        return AppleIntelligenceSetReading(
            set: set,
            recordsOnDisk: onDisk.count,
            eliminating: records.filter(\.isEliminating).count,
            latestBytes: bytes,
            folder: folder,
            specifiers: latest.keys.sorted()
        )
    }

    // MARK: Records

    /// Asset types are reverse-DNS names with no underscore, so the first
    /// underscore after the prefix ends the type; the version is the
    /// second-to-last component and the specifier, which can hold underscores,
    /// is what lies between.
    static func identity(fromFileName fileName: String) -> (type: String, specifier: String, version: String)? {
        let prefix = "AutoAssetDescriptors_Entry_"
        guard fileName.hasPrefix(prefix), fileName.hasSuffix(".state") else { return nil }
        let name = String(fileName.dropFirst(prefix.count).dropLast(".state".count))
        guard let underscore = name.firstIndex(of: "_") else { return nil }
        let type = String(name[..<underscore])
        let rest = name[name.index(after: underscore)...].split(separator: "_", omittingEmptySubsequences: false).map(String.init)
        guard type.hasPrefix("com."), rest.count >= 3 else { return nil }
        let version = rest[rest.count - 2]
        let specifier = rest[0..<(rest.count - 2)].joined(separator: "_")
        return (type, specifier, version)
    }

    /// The descriptor a record wraps, or empty when it can't be read.
    static func descriptor(from data: Data) -> [String: Any] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let coded = plist["SUCorePersistedStatePolicySecureCodedObjectsFields"] as? [String: Any],
              let blob = coded["assetDescriptor"] as? Data,
              let archive = try? PropertyListSerialization.propertyList(from: blob, format: nil),
              let root = KeyedArchiveReader.root(of: archive) as? [String: Any]
        else { return [:] }
        return root
    }

    /// Every key the descriptors of the Unified Asset Framework's records
    /// hold, sorted, for the fingerprint of a macOS build (#387). A key the
    /// reader needs going missing shows up there before it shows up as a
    /// wrong size.
    static func descriptorKeys(fileManager: FileManager = .default, root: String = descriptorsRoot) -> [String] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: root) else { return [] }
        var keys = Set<String>()
        for name in names {
            guard let identity = identity(fromFileName: name), identity.type.hasPrefix("com.apple.MobileAsset.UAF."),
                  let data = fileManager.contents(atPath: root + "/" + name) else { continue }
            keys.formUnion(descriptor(from: data).keys)
        }
        return keys.sorted()
    }

    static func record(identity: (type: String, specifier: String, version: String), data: Data) -> Record {
        let descriptor = descriptor(from: data)
        let bytes = (descriptor["downloadedFilesystemBytes"] as? NSNumber)?.int64Value
        let assetID = (descriptor["assetID"] as? String).flatMap { id in
            id.utf8.count == 40 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
                ? id : nil
        }
        return Record(
            assetType: identity.type,
            specifier: identity.specifier,
            version: identity.version,
            assetID: assetID,
            bytes: bytes,
            // A record whose descriptor can't be read says nothing is there.
            isOnFilesystem: descriptor.isEmpty ? false : descriptor["isOnFilesystem"] as? Bool,
            isEliminating: (descriptor["secureOperationEliminating"] as? Bool) ?? false
        )
    }

    /// Checks the one named path, as `folderState` does, without listing.
    static func assetState(_ record: Record, root: String = assetsRoot) -> AssetState {
        guard let id = record.assetID else { return .unknown }
        let folder = folderName(for: record.assetType)
        var info = stat()
        if lstat(root + "/" + folder + "/purpose_auto/" + id + ".asset", &info) == 0 { return .present }
        return errno == ENOENT ? .missing : .unknown
    }

    /// Of two records for one asset, the newer version, whatever order the
    /// records were read in. Same version with different sizes: size unknown.
    static func newer(_ known: Record, _ other: Record) -> Record {
        if versionIsOrdered(known.version, before: other.version) { return other }
        if versionIsOrdered(other.version, before: known.version) || known.bytes == other.bytes { return known }
        return Record(assetType: known.assetType, specifier: known.specifier, version: known.version,
                      assetID: known.assetID, bytes: nil, isOnFilesystem: known.isOnFilesystem,
                      isEliminating: known.isEliminating)
    }

    /// Orders versions like `600.0.81600.13.202072,0` numerically, component
    /// by component, so 10 sorts after 9.
    static func versionIsOrdered(_ lhs: String, before rhs: String) -> Bool {
        let left = lhs.split(whereSeparator: { $0 == "." || $0 == "," }).map { Int($0) ?? 0 }
        let right = rhs.split(whereSeparator: { $0 == "." || $0 == "," }).map { Int($0) ?? 0 }
        for (a, b) in zip(left, right) where a != b { return a < b }
        return left.count < right.count
    }

    // MARK: Folders

    /// macOS will not list these folders, even to an admin, but it still says how
    /// many entries a folder has and whether a named entry exists. After a
    /// removal a folder keeps at most `purpose_auto` with the catalog XML and its
    /// `.purged` copy; anything else counts as files (RemoveMacAI's rule).
    static func folderState(_ assetType: String, root: String = assetsRoot,
                            fileManager: FileManager = .default) -> AppleIntelligenceFolderState {
        let name = folderName(for: assetType)
        let folder = root + "/" + name
        var info = stat()
        if lstat(folder, &info) != 0 { return errno == ENOENT ? .missing : .unknown }
        guard let top = entryCount(folder) else { return .unknown }
        let purpose = folder + "/purpose_auto"
        guard fileManager.fileExists(atPath: purpose) else { return top > 0 ? .holdsFiles : .empty }
        guard let inner = entryCount(purpose) else { return .unknown }
        let catalog = [name + ".xml", name + ".xml.purged"].filter { fileManager.fileExists(atPath: purpose + "/" + $0) }
        return (top > 1 || inner > catalog.count) ? .holdsFiles : .empty
    }

    /// The folder an asset type's files sit in: `com.apple.MobileAsset.X` is
    /// `com_apple_MobileAsset_X`.
    static func folderName(for assetType: String) -> String {
        assetType.replacingOccurrences(of: ".", with: "_")
    }

    /// Entries in a folder from its attributes rather than a listing, or nil.
    static func entryCount(_ path: String) -> Int? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.dirattr = attrgroup_t(ATTR_DIR_ENTRYCOUNT)
        var reply: (length: UInt32, count: UInt32) = (0, 0)
        let status = withUnsafeMutableBytes(of: &reply) { buffer in
            getattrlist(path, &request, buffer.baseAddress, buffer.count, 0)
        }
        return status == 0 && reply.length >= UInt32(MemoryLayout.size(ofValue: reply)) ? Int(reply.count) : nil
    }
}

/// Rebuilds the root object of an NSKeyedArchiver archive read as a plain
/// property list, so a descriptor's fields can be read by key without
/// unarchiving Apple's private classes. PropertyListSerialization returns UID
/// references as opaque values whose description is
/// `<CFKeyedArchiverUID 0x…>{value = N}`; N indexes `$objects`.
nonisolated enum KeyedArchiveReader {
    static func root(of plist: Any) -> Any? {
        guard let archive = plist as? [String: Any],
              archive["$archiver"] as? String == "NSKeyedArchiver",
              let objects = archive["$objects"] as? [Any],
              let top = archive["$top"] as? [String: Any],
              let reference = top["root"] ?? top.values.first
        else { return nil }
        var visiting = Set<Int>()
        return resolve(reference, objects: objects, visiting: &visiting, depth: 0)
    }

    static func uid(_ value: Any) -> Int? {
        let description = String(describing: value)
        guard description.hasPrefix("<CFKeyedArchiverUID"), let open = description.range(of: "{value = "),
              let close = description.range(of: "}", range: open.upperBound..<description.endIndex)
        else { return nil }
        return Int(description[open.upperBound..<close.lowerBound])
    }

    private static func resolve(_ value: Any, objects: [Any], visiting: inout Set<Int>, depth: Int) -> Any {
        guard depth < 64 else { return NSNull() }
        if let index = uid(value) {
            guard index >= 0, index < objects.count, !visiting.contains(index) else { return NSNull() }
            visiting.insert(index)
            defer { visiting.remove(index) }
            return resolve(objects[index], objects: objects, visiting: &visiting, depth: depth + 1)
        }
        if let text = value as? String { return text == "$null" ? NSNull() : text }
        if let array = value as? [Any] {
            return array.map { resolve($0, objects: objects, visiting: &visiting, depth: depth + 1) }
        }
        guard let dictionary = value as? [String: Any] else { return value }
        if let keys = dictionary["NS.keys"] as? [Any], let values = dictionary["NS.objects"] as? [Any], keys.count == values.count {
            var out: [String: Any] = [:]
            for (key, inner) in zip(keys, values) {
                let name = resolve(key, objects: objects, visiting: &visiting, depth: depth + 1)
                out[(name as? String) ?? String(describing: name)] = resolve(inner, objects: objects, visiting: &visiting, depth: depth + 1)
            }
            return out
        }
        if let values = dictionary["NS.objects"] as? [Any], dictionary["NS.keys"] == nil {
            return values.map { resolve($0, objects: objects, visiting: &visiting, depth: depth + 1) }
        }
        var out: [String: Any] = [:]
        for (key, inner) in dictionary where key != "$class" {
            out[key] = resolve(inner, objects: objects, visiting: &visiting, depth: depth + 1)
        }
        return out
    }
}

/// The configuration profile that keeps removed models from downloading again.
/// It forces `DownloadServerBaseURLOverride-<assetType>` in `com.apple.MobileAsset`
/// to an address that refuses the download, which `mobileassetd` reads from
/// `/Library/Managed Preferences` (technique from pared). It holds nothing
/// else; removing it is the whole undo, and only the user can do that.
nonisolated enum AppleIntelligenceDownloadBlock {
    static let profileIdentifier = "io.getpurge.app.apple-intelligence-models"
    static let domain = "com.apple.MobileAsset"
    static let keyPrefix = "DownloadServerBaseURLOverride-"
    /// Apple's download server, at a path it has nothing under. It answers 403
    /// at once, which the download service takes as a final failure, so a
    /// blocked download ends in about two seconds (#570). It has to be a valid
    /// URL: `mobileassetd` drops one it can't parse and downloads from Apple.
    static let blockedURL = "https://updates.cdn-apple.com/purge-blocked/"
    /// What earlier versions put in the profile. A refused connection or a name
    /// that never resolves is retried with backoff for up to an hour per asset,
    /// and a macOS update waits on those downloads, so it stalled (#570). Still
    /// read as Purge's block, but a profile with one of these needs replacing.
    static let earlierBlockedURLs = ["https://127.0.0.1:9/purge-blocked/"]
    static let managedPreferences = "/Library/Managed Preferences/com.apple.MobileAsset.plist"

    /// The name System Settings lists the profile under. The steps that send the
    /// user there quote it, so both read this one value (#187). It stays in
    /// English: an installed profile keeps the name it was installed with, and
    /// every earlier release used this one, so a translated name could send the
    /// user looking for a profile System Settings doesn't list.
    static let profileDisplayName = "Purge: Apple Intelligence models removed"

    /// The types a new profile has to block: the ones already in force plus the
    /// ones being removed now. The profile keeps one identifier and UUID, so
    /// installing it replaces the earlier one; a profile that named only the
    /// sets removed today would silently free the ones removed last time.
    static func typesToBlock(installed: [String], adding: [String]) -> [String] {
        Array(Set(installed).union(adding)).sorted()
    }

    static func profileData(blocking types: [String]) throws -> Data {
        var settings: [String: Any] = [:]
        for type in types { settings[keyPrefix + type] = blockedURL }
        let payloadID = profileIdentifier + ".mobileasset"
        let payload: [String: Any] = [
            "PayloadType": "com.apple.ManagedClient.preferences",
            "PayloadVersion": 1,
            "PayloadIdentifier": payloadID,
            "PayloadUUID": stableUUID(payloadID),
            "PayloadDisplayName": String(localized: "Block Apple Intelligence model downloads"),
            "PayloadContent": [domain: ["Forced": [["mcx_preference_settings": settings]]]],
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": profileIdentifier,
            "PayloadUUID": stableUUID(profileIdentifier),
            "PayloadDisplayName": profileDisplayName,
            "PayloadDescription": String(localized:
                "Stops macOS downloading the Apple Intelligence models Purge removed. Remove this profile, or choose Download Again in Purge, to let them come back."),
            "PayloadOrganization": "Purge",
            "PayloadScope": "System",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [payload],
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    /// A stable name-based UUID per identifier, so installing a new version
    /// replaces the old one instead of adding a second profile. Version 5 shape
    /// over a SHA-256 prefix; the hash only has to be stable, not standard.
    static func stableUUID(_ name: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        var bytes = [UInt8](repeating: 0, count: 16)
        for (index, byte) in name.utf8.enumerated() {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
            bytes[index % 16] ^= UInt8(truncatingIfNeeded: hash >> UInt64((index % 8) * 8))
        }
        for index in 0..<16 { bytes[index] ^= UInt8(truncatingIfNeeded: hash >> UInt64((index % 8) * 8)) }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return uuid.uuidString
    }

    /// The asset types the installed managed preferences block with Purge's
    /// URLs, from one read of the file `mobileassetd` itself reads, so it says
    /// what the daemon sees. Empty when no profile is in force or the file
    /// can't be read. One read, so the two lists always describe the same
    /// profile: a profile that goes between two reads could otherwise look
    /// current (#570).
    static func blocks(path: String = managedPreferences, fileManager: FileManager = .default) -> AppleIntelligenceBlocks {
        // Only "no such file" is no profile in force. Any other failure, such
        // as a folder on the way that can't be searched, says nothing either
        // way, so it is marked unreadable rather than taken for no profile.
        // `fileExists` can't tell those apart: it answers false for both.
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return AppleIntelligenceBlocks()
        } catch {
            return AppleIntelligenceBlocks(isReadable: false)
        }
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return AppleIntelligenceBlocks(isReadable: false)
        }
        var blocks = AppleIntelligenceBlocks()
        for (key, value) in plist {
            guard key.hasPrefix(keyPrefix), let url = value as? String else { continue }
            let type = String(key.dropFirst(keyPrefix.count))
            if url == blockedURL {
                blocks.current.append(type)
            } else if earlierBlockedURLs.contains(url) {
                blocks.outdated.append(type)
            }
        }
        blocks.current.sort()
        blocks.outdated.sort()
        return blocks
    }

    /// Every type Purge's block covers, with today's address or an earlier one.
    static func installedBlocks(path: String = managedPreferences, fileManager: FileManager = .default) -> [String] {
        blocks(path: path, fileManager: fileManager).installed
    }

    /// The types an earlier version's profile blocks with an address that
    /// stalls macOS updates (#570).
    static func outdatedBlocks(path: String = managedPreferences, fileManager: FileManager = .default) -> [String] {
        blocks(path: path, fileManager: fileManager).outdated
    }

    /// Where the profile is written for System Settings to pick up: a folder of
    /// Purge's own under the user's temporary directory. Earlier versions wrote
    /// it to Downloads, which put a file there and could prompt for access (#179).
    static var profileDirectoryURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("io.getpurge.app.profiles", isDirectory: true)
    }

    static let profileFileName = "Purge Apple Intelligence Models.mobileconfig"

    /// Writes the profile and returns where. The write is atomic: it lands in a
    /// temporary file that then replaces whatever is at the path, so a link
    /// planted there is replaced rather than followed.
    @discardableResult
    static func writeProfile(_ data: Data, in directory: URL = profileDirectoryURL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(profileFileName)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Removes the profile Purge wrote, and only that: a regular file at the
    /// path. The delete comes after a wait of up to ten minutes, so anything
    /// else that turned up there meanwhile, a folder or a link, is left alone.
    /// The attributes are read without following a link.
    static func removeProfile(at url: URL, fileManager: FileManager = .default) {
        guard let type = try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
              type == .typeRegular
        else { return }
        try? fileManager.removeItem(at: url)
    }

    static let profilesPaneURLs = [
        "x-apple.systempreferences:com.apple.Profiles-Settings.extension",
        "x-apple.systempreferences:com.apple.preferences.configurationprofiles",
    ]
}

/// Other accounts on this Mac, from `dscl`, and whether each uses Apple
/// Intelligence according to its opt-in preference file. Another account's
/// Library is not readable from this one, which reads as unknown.
nonisolated enum AppleIntelligenceAccounts {
    static let optInPlist = "Library/Preferences/com.apple.CloudSubscriptionFeatures.optIn.plist"

    static func others() async -> [AppleIntelligenceAccount] {
        guard let listing = await ProcessRunner.runAsync(
            executablePath: "/usr/bin/dscl", arguments: [".", "-list", "/Users", "UniqueID"], timeout: 15
        ), listing.succeeded else { return [] }
        return parse(listing.stdoutText, currentUID: Int(getuid())).map { name in
            AppleIntelligenceAccount(name: name, usage: usage(home: "/Users/\(name)"))
        }
    }

    /// Account names with a user id of 500 or more, other than the current one.
    static func parse(_ listing: String, currentUID: Int) -> [String] {
        var names: [String] = []
        for line in listing.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, let uid = Int(parts[parts.count - 1]), uid >= 500, uid != currentUID else { continue }
            names.append(String(parts[0]))
        }
        return names.sorted()
    }

    /// With no Apple Account signed in the key is `device`; signed in, it is the
    /// account's DSID. Any true boolean counts as using it; an opted-out key does not.
    static func usage(home: String, fileManager: FileManager = .default) -> AppleIntelligenceAccount.Usage {
        let path = home + "/" + optInPlist
        guard fileManager.isReadableFile(atPath: path) else {
            return fileManager.isReadableFile(atPath: home + "/Library/Preferences") ? .off : .unknown
        }
        guard let plist = readPlistDictionary(atPath: path, fileManager: fileManager) else { return .unknown }
        for (key, value) in plist {
            guard let flag = value as? Bool, flag else { continue }
            if key.lowercased().contains("opt_out") || key.lowercased().contains("opted_out") { continue }
            return .usesAppleIntelligence
        }
        return .off
    }
}

/// Runs the embedded `io.getpurge.assetworker` for one private call and reads
/// its JSON reply. A crash of the worker is reported as such, not as a Purge crash.
nonisolated enum AppleIntelligenceWorker {
    nonisolated struct Outcome {
        let ok: Bool
        let result: [String: Any]
        /// The whole failure, userInfo included. It goes in the details and the
        /// log; the row shows `problem`.
        let error: String?
        /// The `NSError` behind the failure, when the service or the connection
        /// gave one. The worker's own refusals have neither.
        let domain: String?
        let code: Int?
        /// `domain code: description`, without the userInfo that follows it in `error`.
        let summary: String?

        init(ok: Bool, result: [String: Any], error: String?,
             domain: String? = nil, code: Int? = nil, summary: String? = nil) {
            self.ok = ok
            self.result = result
            self.error = error
            self.domain = domain
            self.code = code
            self.summary = summary
        }

        /// The reason short enough for the row. The row has one or two lines,
        /// and the full text once cut the code off (#343).
        var problem: String {
            AppleIntelligenceWorker.connectionProblem(domain: domain, code: code)
                ?? summary ?? error ?? String(localized: "no reason given")
        }

        /// One line for the details: what was asked, about what, and the whole answer.
        func detailLine(op: String, subject: String) -> String {
            "\(op) \(subject): \(error ?? "no reason given")"
        }

        /// The connection to the service broke rather than the service saying
        /// no. The service starts on demand and can go away mid-request, so
        /// these are worth asking again; a release or a subscription asked
        /// twice is the same request.
        var isConnectionDrop: Bool {
            AppleIntelligenceWorker.connectionProblem(domain: domain, code: code) != nil
        }
    }

    /// The three ways the connection to macOS's asset service fails, in plain
    /// words: it was interrupted, it was never made, or the reply could not be
    /// read. Nil for any other error, which keeps its own text.
    static func connectionProblem(domain: String?, code: Int?) -> String? {
        guard domain == NSCocoaErrorDomain, let code else { return nil }
        switch code {
        case NSXPCConnectionInterrupted:
            return String(localized: "macOS's asset service stopped before it answered")
        case NSXPCConnectionInvalid:
            return String(localized: "macOS's asset service couldn't be reached")
        case NSXPCConnectionReplyInvalid:
            return String(localized: "macOS's asset service sent an answer Purge couldn't read")
        default:
            return nil
        }
    }

    /// The text behind the row's Details button, made to be pasted into a bug
    /// report: the Purge and macOS versions, then one line per failed call.
    /// The lines are the service's own words, so they stay as they came.
    /// `serviceLog` is what the asset service itself logged meanwhile, which is
    /// the only place its reason shows when it drops the connection (#343).
    static func details(_ lines: [String], serviceLog: [String] = [],
                        purge: String = AppleIntelligenceWorker.purgeVersion,
                        system: String = ProcessInfo.processInfo.operatingSystemVersionString) -> String? {
        guard !lines.isEmpty else { return nil }
        // A blank line between requests: each one wraps over several lines.
        var parts = ["Purge \(purge), macOS \(system)"] + lines
        if !serviceLog.isEmpty {
            parts.append((["assetsubscriptiond log:"] + serviceLog).joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    static var purgeVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    /// The op, its sets and `clearText` are public on purpose: they are the
    /// only way to read a failed removal from someone's log (#343). The whole
    /// answer, description included, is private. The Details button is where
    /// a user copies that.
    private static let log = Logger(subsystem: "io.getpurge.app", category: "apple-intelligence")

    /// The part of a failure that goes in the log unredacted. For an error
    /// macOS returned that is its domain and code, which are what tell one
    /// failure from another. The description and the userInfo are whatever
    /// macOS put there and could name a file, so they are left out. Purge's
    /// and the worker's own refusals are fixed sentences with Apple's set
    /// names, and go whole.
    static func clearText(of outcome: Outcome) -> String {
        guard let domain = outcome.domain else { return outcome.error ?? "no reason given" }
        return "\(domain) \(outcome.code.map(String.init) ?? "?")"
    }

    /// Calls whose failure the store expects and ignores. Download Again
    /// clears Purge's old subscriptions before it asks again, and a name that
    /// was never subscribed may answer with an error. Logged as an error, that
    /// line would point a reader at the wrong call.
    static let ignoredFailures: Set<String> = ["unsubscribe"]

    static var executableURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/io.getpurge.assetworker")
    }

    /// Runs one call and writes a failed one to the log.
    static func run(_ op: String, _ input: [String: Any] = [:], timeout: TimeInterval) async -> Outcome {
        let outcome = await call(op, input, timeout: timeout)
        if !outcome.ok {
            let subject = subject(of: input)
            let clear = clearText(of: outcome)
            if ignoredFailures.contains(op) {
                log.debug("\(op, privacy: .public) \(subject, privacy: .public) answered: \(clear, privacy: .public)")
            } else {
                log.error("\(op, privacy: .public) \(subject, privacy: .public) failed: \(clear, privacy: .public); whole answer: \(outcome.error ?? "no reason given", privacy: .private)")
            }
        }
        return outcome
    }

    /// What a call was about, for the log and the details: the set or the
    /// subscription names it carried.
    static func subject(of input: [String: Any]) -> String {
        if let set = input["assetSet"] as? String { return set }
        if let sets = input["assetSets"] as? [String] { return sets.joined(separator: ", ") }
        if let names = input["names"] as? [String] { return names.joined(separator: ", ") }
        if let subscriptions = input["subscriptions"] as? [[String: Any]] {
            return subscriptions.compactMap { $0["name"] as? String }.joined(separator: ", ")
        }
        return ""
    }

    /// The worker's JSON reply as an outcome. A reply from a worker that sends
    /// no domain or code still reads; the row then shows its whole text.
    static func outcome(fromReply reply: [String: Any]) -> Outcome {
        Outcome(ok: reply["ok"] as? Bool ?? false,
                result: reply["result"] as? [String: Any] ?? [:],
                error: reply["error"] as? String,
                domain: reply["errorDomain"] as? String,
                code: reply["errorCode"] as? Int,
                summary: reply["errorSummary"] as? String)
    }

    private static func call(_ op: String, _ input: [String: Any], timeout: TimeInterval) async -> Outcome {
        let path = executableURL.path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return Outcome(ok: false, result: [:], error: String(localized: "Purge's asset worker is missing from the app"))
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: input),
              let json = String(data: payload, encoding: .utf8)
        else { return Outcome(ok: false, result: [:], error: String(localized: "request could not be encoded")) }
        guard let output = await ProcessRunner.runAsync(executablePath: path, arguments: [op, json], timeout: timeout + 10)
        else { return Outcome(ok: false, result: [:], error: String(localized: "Purge's asset worker could not be started")) }
        if output.timedOut {
            return Outcome(ok: false, result: [:], error: String(localized: "No answer in \(Int(timeout)) seconds"))
        }
        guard let reply = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any] else {
            // No JSON at all: the worker died before answering, which on a signal
            // means the private interface no longer looks the way it did.
            return Outcome(ok: false, result: [:],
                           error: String(localized: "The asset service call stopped without an answer (status \(Int(output.status)))"))
        }
        return outcome(fromReply: reply)
    }
}

/// What macOS's asset service, `assetsubscriptiond`, logged while Purge's
/// requests ran. When the service drops the connection, the worker gets only
/// NSCocoaErrorDomain 4097 and the reason is in this log (#343), so a failed
/// request's details carry it. Read with `log show`, which keeps private
/// values redacted; nothing is read unless a request failed.
nonisolated enum AppleIntelligenceServiceLog {
    /// The service's request handling (`UAFXPCService`, which also logs a
    /// client it turns away and a relaunch), its faults, and its errors about
    /// releasing. Its other errors are routine catalog checks, dozens a minute.
    static let predicate = #"process == "assetsubscriptiond" AND (eventMessage CONTAINS "UAFXPCService" OR messageType == fault OR (messageType == error AND (eventMessage CONTAINS[c] "reset" OR eventMessage CONTAINS[c] "eliminat" OR eventMessage CONTAINS[c] "unauthorized")))"#

    static let maxLines = 30
    static let maxLineLength = 400

    static func lines(since start: Date) async -> [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let output = await ProcessRunner.runAsync(
            executablePath: "/usr/bin/log",
            arguments: ["show", "--start", formatter.string(from: start.addingTimeInterval(-2)),
                        "--predicate", predicate, "--style", "compact"],
            timeout: 30
        ), output.succeeded else { return [] }
        return parse(output.stdoutText)
    }

    /// One line per entry, newest last, each cut to a readable length. A
    /// message's continuation lines and the header are left out.
    static func parse(_ text: String) -> [String] {
        let entries = text.split(whereSeparator: \.isNewline).map(String.init).filter { line in
            line.first?.isNumber == true
        }
        return entries.suffix(maxLines).map { line in
            line.count > maxLineLength ? String(line.prefix(maxLineLength)) + "…" : line
        }
    }
}

/// Free blocks only, with no purgeable accounting. On macOS 27 freshly
/// downloaded models are purgeable, so they vanish from the figure System
/// Settings shows but not from this one; the two together say what a removal
/// really gave back.
nonisolated enum VolumeRawCapacityReader {
    static func readAvailableBytes(for url: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
              let available = values.volumeAvailableCapacity
        else { return nil }
        return Int64(available)
    }
}

/// A property list file read as a dictionary, or nil when it can't be read.
private nonisolated func readPlistDictionary(atPath path: String, fileManager: FileManager) -> [String: Any]? {
    guard let data = fileManager.contents(atPath: path) else { return nil }
    return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
}

/// Purge's download block as one read of the managed preferences found it.
nonisolated struct AppleIntelligenceBlocks: Equatable, Sendable {
    /// Types blocked with today's address.
    var current: [String] = []
    /// Types blocked with an earlier version's address, which stalls macOS
    /// updates (#570).
    var outdated: [String] = []
    /// False when the preferences file is there but couldn't be read, so the
    /// empty lists prove nothing: not that no profile is in force.
    var isReadable = true

    init(current: [String] = [], outdated: [String] = [], isReadable: Bool = true) {
        self.current = current
        self.outdated = outdated
        self.isReadable = isReadable
    }

    /// Every type the block covers, at either address.
    var installed: [String] { (current + outdated).sorted() }
}
