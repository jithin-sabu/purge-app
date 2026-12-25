import Foundation

/// Scans installed app bundles for Universal Mach-O binaries that carry Intel
/// code alongside arm64, without invoking Xcode or `lipo`.
nonisolated enum AppSlimScanner {
    static func scan(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        allowedRoots: [URL]? = nil
    ) async -> [SlimmableApp] {
        guard AppSlimScanPolicy.isAppleSilicon else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let roots = allowedRoots ?? AppFolders.roots(home: home)
            var candidates: [URL] = []
            var seen: Set<String> = []
            for root in roots {
                guard let bundles = AppFolders.appBundleURLs(in: root, home: home) else { continue }
                for bundleURL in bundles {
                    let std = bundleURL.standardizedFileURL
                    guard seen.insert(std.path).inserted else { continue }
                    guard case .eligible = AppSlimScanPolicy.isEligibleBundle(
                        std,
                        home: home,
                        allowedRoots: roots
                    ) else { continue }
                    candidates.append(std)
                }
            }

            let found: [SlimmableApp?] = ConcurrentMap.values(candidates, width: 4) { bundleURL in
                inspectBundle(bundleURL)
            }
            return found.compactMap { $0 }.sorted { lhs, rhs in
                if lhs.reclaimableBytes != rhs.reclaimableBytes {
                    return lhs.reclaimableBytes > rhs.reclaimableBytes
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }.value
    }

    static func inspectBundle(_ appURL: URL) -> SlimmableApp? {
        let fm = FileManager.default
        let sealedPlainPaths = CodeResourcesInspector.sealedPlainFilePaths(inAppBundle: appURL)
        guard let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else { return nil }

        var universalCount = 0
        var reclaimableBytes: Int64 = 0

        for case let itemURL as URL in enumerator {
            if Task.isCancelled { return nil }
            let path = itemURL.path
            if path.contains("/_CodeSignature/") || itemURL.lastPathComponent == "_CodeSignature" {
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true
            else { continue }

            let ext = itemURL.pathExtension.lowercased()
            if !ext.isEmpty && AppSlimScanPolicy.skippedAssetExtensions.contains(ext) {
                continue
            }

            let canonical = itemURL.deletingLastPathComponent()
                .resolvingSymlinksInPath()
                .appendingPathComponent(itemURL.lastPathComponent)
                .standardizedFileURL.path
            if sealedPlainPaths.contains(canonical) { continue }

            if let slice = MachOFatThinner.inspectArm64Slice(at: itemURL), slice.reclaimableBytes > 0 {
                universalCount += 1
                reclaimableBytes += slice.reclaimableBytes
            }
        }

        guard universalCount > 0, reclaimableBytes > 0 else { return nil }

        let bundle = Bundle(url: appURL)
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let bundleID = bundle?.bundleIdentifier ?? ""
        let version = (bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let sizeBytes = FolderSizing.directoryByteSize(at: appURL)
        let running = AppSlimScanPolicy.isApplicationRunning(at: appURL)

        return SlimmableApp(
            id: appURL.standardizedFileURL.path,
            name: displayName,
            bundleURL: appURL.standardizedFileURL,
            bundleIdentifier: bundleID,
            version: version,
            universalBinaryCount: universalCount,
            reclaimableBytes: reclaimableBytes,
            bundleSizeBytes: sizeBytes,
            isRunning: running
        )
    }
}
