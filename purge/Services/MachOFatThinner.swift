import Darwin
import Foundation

/// Pure-Swift Universal Mach-O (FAT) parser and arm64 slice extractor.
/// Does not require Xcode or `lipo`.
nonisolated enum MachOFatThinner {
    private static let minimumBinaryBytes: UInt64 = 4096
    private static let arm64CPUType: UInt32 = 0x0100_000C
    private static let fatMagic32: UInt32 = 0xCAFE_BABE
    private static let fatMagic64: UInt32 = 0xCAFE_BABF
    private static let machOMagic64LE: UInt32 = 0xFEED_FACF

    static func inspectArm64Slice(at url: URL) -> MachOArm64Slice? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeRegular,
              let sizeNum = attrs[.size] as? NSNumber
        else { return nil }

        let fileSize = sizeNum.uint64Value
        guard fileSize >= minimumBinaryBytes,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 8), header.count == 8 else {
            return nil
        }

        let magic = header.readUInt32BE(at: 0)
        let nfat = header.readUInt32BE(at: 4)

        // Java .class files share 0xCAFEBABE, so require a plausible slice count (2...16).
        guard nfat >= 2, nfat <= 16 else { return nil }

        let is64BitFat: Bool
        let archRecordSize: Int
        if magic == fatMagic32 {
            is64BitFat = false
            archRecordSize = 20
        } else if magic == fatMagic64 {
            is64BitFat = true
            archRecordSize = 32
        } else {
            return nil
        }

        let tableBytes = Int(nfat) * archRecordSize
        let headerEnd = UInt64(8 + tableBytes)
        guard fileSize > headerEnd,
              let tableData = try? handle.read(upToCount: tableBytes),
              tableData.count == tableBytes
        else { return nil }

        var arm64Candidate: (offset: UInt64, size: UInt64)?
        var hasOtherSlice = false

        for index in 0..<Int(nfat) {
            let base = index * archRecordSize
            let cpuType = tableData.readUInt32BE(at: base)
            let offset: UInt64
            let size: UInt64
            if is64BitFat {
                offset = tableData.readUInt64BE(at: base + 8)
                size = tableData.readUInt64BE(at: base + 16)
            } else {
                offset = UInt64(tableData.readUInt32BE(at: base + 8))
                size = UInt64(tableData.readUInt32BE(at: base + 12))
            }

            guard offset >= headerEnd,
                  size >= minimumBinaryBytes,
                  offset <= fileSize,
                  size <= fileSize - offset
            else {
                return nil
            }

            if cpuType == arm64CPUType {
                if arm64Candidate == nil {
                    arm64Candidate = (offset, size)
                }
            } else {
                hasOtherSlice = true
            }
        }

        guard hasOtherSlice, let slice = arm64Candidate else { return nil }

        do {
            try handle.seek(toOffset: slice.offset)
            guard let sliceMagicData = try handle.read(upToCount: 4),
                  sliceMagicData.count == 4,
                  sliceMagicData.readUInt32LE(at: 0) == machOMagic64LE
            else { return nil }
        } catch {
            return nil
        }

        return MachOArm64Slice(offset: slice.offset, size: slice.size, originalFileSize: fileSize)
    }

    @discardableResult
    static func thinToArm64InPlace(at url: URL) throws -> Int64 {
        guard let slice = inspectArm64Slice(at: url) else { return 0 }

        let fm = FileManager.default
        let originalAttrs = try fm.attributesOfItem(atPath: url.path)
        let readHandle = try FileHandle(forReadingFrom: url)
        defer { try? readHandle.close() }
        try readHandle.seek(toOffset: slice.offset)

        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".purge-thin-\(UUID().uuidString)", isDirectory: false)
        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw NSError(domain: "Purge.AppSlimmer", code: -1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Could not create a temporary file while thinning.")
            ])
        }

        var cleanupTemp = true
        defer {
            if cleanupTemp {
                try? fm.removeItem(at: tempURL)
            }
        }

        let writeHandle = try FileHandle(forWritingTo: tempURL)
        do {
            let chunkSize = 4_194_304
            var remaining = slice.size
            while remaining > 0 {
                let toRead = Int(min(UInt64(chunkSize), remaining))
                guard let chunk = try readHandle.read(upToCount: toRead), !chunk.isEmpty else {
                    throw NSError(domain: "Purge.AppSlimmer", code: -2, userInfo: [
                        NSLocalizedDescriptionKey: String(localized: "Could not read the arm64 slice from this binary.")
                    ])
                }
                try writeHandle.write(contentsOf: chunk)
                remaining -= UInt64(chunk.count)
            }
            try writeHandle.close()
        } catch {
            try? writeHandle.close()
            throw error
        }

        var attrsToApply: [FileAttributeKey: Any] = [:]
        if let permissions = originalAttrs[.posixPermissions] {
            attrsToApply[.posixPermissions] = permissions
        }
        if let modified = originalAttrs[.modificationDate] {
            attrsToApply[.modificationDate] = modified
        }
        if !attrsToApply.isEmpty {
            try? fm.setAttributes(attrsToApply, ofItemAtPath: tempURL.path)
        }

        if Darwin.rename(tempURL.path, url.path) != 0 {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        cleanupTemp = false
        return slice.reclaimableBytes
    }
}

/// Inspects `_CodeSignature/CodeResources` plists inside an app bundle to avoid
/// mutating plain files that are sealed by hash in a parent bundle's signature.
nonisolated enum CodeResourcesInspector {
    static func sealedPlainFilePaths(inAppBundle appURL: URL) -> Set<String> {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else { return [] }

        var sealedPaths: Set<String> = []
        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent == "CodeResources",
                  fileURL.deletingLastPathComponent().lastPathComponent == "_CodeSignature",
                  let values = try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
                  values.isSymbolicLink != true
            else { continue }

            let bundleBase = fileURL.deletingLastPathComponent().deletingLastPathComponent()
            guard let data = try? Data(contentsOf: fileURL),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
            else { continue }

            for key in ["files", "files2"] {
                guard let entries = plist[key] as? [String: Any] else { continue }
                for (relativePath, rawEntry) in entries where isPlainFileSignatureEntry(rawEntry) {
                    let resolved = bundleBase.resolvingSymlinksInPath()
                        .appendingPathComponent(relativePath)
                        .standardizedFileURL.path
                    sealedPaths.insert(resolved)
                }
            }
        }
        return sealedPaths
    }

    private static func isPlainFileSignatureEntry(_ entry: Any) -> Bool {
        if entry is Data { return true }
        guard let dict = entry as? [String: Any] else { return false }
        if dict["nested"] != nil || dict["cdhash"] != nil { return false }
        return dict["hash"] != nil || dict["hash2"] != nil
    }
}

private extension Data {
    func readUInt32BE(at offset: Int) -> UInt32 {
        (UInt32(self[offset]) << 24)
            | (UInt32(self[offset + 1]) << 16)
            | (UInt32(self[offset + 2]) << 8)
            | UInt32(self[offset + 3])
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }

    func readUInt64BE(at offset: Int) -> UInt64 {
        (UInt64(readUInt32BE(at: offset)) << 32) | UInt64(readUInt32BE(at: offset + 4))
    }
}
