import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Strict allowlist and safety gate for regenerable chat app caches and logs
/// (WeChat 3.x/4.x, WeCom, QQ/QQ NT, DingTalk, Feishu/Lark, Telegram Desktop,
/// Discord, and Slack).
///
/// Rules enforced here:
/// - Only regenerable caches and diagnostic logs are matched (all `.safe`).
///   Chat media, received files, stickers, emojis, and WebView data are excluded.
/// - Message databases (including `-wal`, `-shm`, and `-journal` sidecars),
///   credentials, cookies, and login state are NEVER matched and explicitly
///   rejected even if nested inside a cache folder.
/// - Target directories are emptied entry by entry (`shouldDeleteContentsOnly`),
///   leaving the app's own folder structure intact.
/// - Every path is refused while its owning chat app is running, both during
///   discovery and again right before `FileDeleter` moves each entry to Trash.
/// - Purge's existing native Telegram media cache rule is untouched.
nonisolated enum ChatAppScanPolicy {
    /// Additional roots outside `Library/Application Support/` and `Library/Containers/`
    /// that `DeletionSafetyPolicy.shapeRuleRoots` needs for symlink checking.
    static let extraShapeRuleRoots: [String] = [
        "Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat/",
        "Library/Caches/DingTalk/"
    ]

    /// Path segments or suffixes that always indicate message databases, auth state,
    /// backups, or shared non-cache data. Compared case-insensitively.
    private static let forbiddenSegments: Set<String> = [
        "db_storage",
        "nt_db",
        "key_datas",
        "local storage",
        "session storage",
        "indexeddb",
        "cookies",
        "backup",
        "login",
        "all_users",
        "all users",
        "wmpf",
        "web storage"
    ]

    private static let forbiddenFileSuffixes: [String] = [
        ".db",
        ".db-wal",
        ".db-shm",
        ".db-journal",
        ".sqlite",
        ".sqlite-wal",
        ".sqlite-shm",
        ".sqlite-journal",
        ".sqlite3",
        ".sqlite3-wal",
        ".sqlite3-shm",
        ".sqlite3-journal"
    ]

    private struct FixedRootSpec {
        let app: ChatAppKind
        let rootRelative: String
        let needsFullDiskAccess: Bool
        let leaves: [String]
    }

    /// Fixed-depth target specs relative to `home`.
    private static let fixedRootSpecs: [FixedRootSpec] = [
        // WeChat shared group cache
        FixedRootSpec(
            app: .wechat,
            rootRelative: "Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat",
            needsFullDiskAccess: true,
            leaves: ["Caches"]
        ),
        // WeChat sandbox container cache (covered by container rule too, included for app ownership)
        FixedRootSpec(
            app: .wechat,
            rootRelative: "Library/Containers/com.tencent.xinWeChat/Data/Library",
            needsFullDiskAccess: true,
            leaves: ["Caches"]
        ),
        // WeCom sandbox container caches
        FixedRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.WeWorkMac/Data/Library",
            needsFullDiskAccess: true,
            leaves: ["Caches"]
        ),
        FixedRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.MacWXWork/Data/Library",
            needsFullDiskAccess: true,
            leaves: ["Caches"]
        ),
        // QQ container cache
        FixedRootSpec(
            app: .qq,
            rootRelative: "Library/Containers/com.tencent.qq/Data/Library",
            needsFullDiskAccess: true,
            leaves: ["Caches"]
        ),
        // DingTalk (Application Support, Caches, and sandbox containers)
        FixedRootSpec(
            app: .dingtalk,
            rootRelative: "Library/Application Support/DingTalkMac",
            needsFullDiskAccess: false,
            leaves: ["Logs", "temp", "web_cache"]
        ),
        FixedRootSpec(
            app: .dingtalk,
            rootRelative: "Library/Caches/DingTalk",
            needsFullDiskAccess: false,
            leaves: ["Cache", "GPUCache", "Code Cache", "Logs", "temp", "web_cache"]
        ),
        FixedRootSpec(
            app: .dingtalk,
            rootRelative: "Library/Containers/com.dingtalk.mac/Data/Library/Caches",
            needsFullDiskAccess: true,
            leaves: ["Cache", "GPUCache", "Code Cache", "Logs", "temp", "web_cache"]
        ),
        FixedRootSpec(
            app: .dingtalk,
            rootRelative: "Library/Containers/com.alibaba.DingTalkMac/Data/Library/Caches",
            needsFullDiskAccess: true,
            leaves: ["Cache", "GPUCache", "Code Cache", "Logs", "temp", "web_cache"]
        ),
        // Feishu / Lark non-SDK logs and web cache
        FixedRootSpec(
            app: .feishu,
            rootRelative: "Library/Application Support/LarkShell",
            needsFullDiskAccess: false,
            leaves: ["logs", "web_cache"]
        ),
        FixedRootSpec(
            app: .feishu,
            rootRelative: "Library/Application Support/Feishu",
            needsFullDiskAccess: false,
            leaves: ["logs", "web_cache"]
        ),
        FixedRootSpec(
            app: .feishu,
            rootRelative: "Library/Containers/com.electron.lark/Data/Library/Application Support/LarkShell",
            needsFullDiskAccess: true,
            leaves: ["logs", "web_cache"]
        ),
        // Telegram Desktop (non-MAS) — never touches tdata/key_datas or native Telegram
        FixedRootSpec(
            app: .telegram,
            rootRelative: "Library/Application Support/Telegram Desktop/tdata",
            needsFullDiskAccess: false,
            leaves: ["user_data/cache", "dumps"]
        ),
        // Discord & Slack logs (Chromium caches are already found by applicationSupportCacheItems)
        FixedRootSpec(
            app: .discord,
            rootRelative: "Library/Application Support/discord",
            needsFullDiskAccess: false,
            leaves: ["logs"]
        ),
        FixedRootSpec(
            app: .slack,
            rootRelative: "Library/Application Support/Slack",
            needsFullDiskAccess: false,
            leaves: ["logs"]
        )
    ]

    private struct WildcardRootSpec {
        let app: ChatAppKind
        let rootRelative: String
        let wildcardDepth: Int // number of variable segments (account / version / corp / uid)
        let needsFullDiskAccess: Bool
        let skipSegmentNames: Set<String>
        let leaves: [String]
    }

    private static let wechat4Leaves: [String] = ["cache", "temp", "log"]
    private static let wechat3Leaves: [String] = ["Avatar", "Cache", "Temp", "Log"]
    private static let wecomProfileLeaves: [String] = ["Caches/Temp", "Caches/Thumb", "Caches/Avator"]
    private static let wecomCorpLeaves: [String] = ["Cache", "Temp", "Log"]
    private static let qqAccountLeaves: [String] = [
        "nt_qq/nt_data/Cache",
        "nt_qq/nt_data/Thumb",
        "nt_qq_global/nt_temp",
        "nt_qq_global/Cache",
        "nt_qq_global/Logs",
        "Cache",
        "Temp"
    ]
    private static let feishuSDKLeaves: [String] = ["cache", "log"]

    private static let wildcardRootSpecs: [WildcardRootSpec] = [
        WildcardRootSpec(
            app: .wechat,
            rootRelative: "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: ["all_users", "backup", "wmpf", "login"],
            leaves: wechat4Leaves
        ),
        WildcardRootSpec(
            app: .wechat,
            rootRelative: "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat",
            wildcardDepth: 2,
            needsFullDiskAccess: true,
            skipSegmentNames: ["all users"],
            leaves: wechat3Leaves
        ),
        WildcardRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            leaves: wecomProfileLeaves
        ),
        WildcardRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.MacWXWork/Data/Documents/Profiles",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            leaves: wecomProfileLeaves
        ),
        WildcardRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.WeWorkMac/Data/Library/Application Support/WXWork/Data",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            leaves: wecomCorpLeaves
        ),
        WildcardRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.MacWXWork/Data/Library/Application Support/WXWork/Data",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            leaves: wecomCorpLeaves
        ),
        WildcardRootSpec(
            app: .qq,
            rootRelative: "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            leaves: qqAccountLeaves
        ),
        WildcardRootSpec(
            app: .feishu,
            rootRelative: "Library/Application Support/LarkShell/sdk_storage",
            wildcardDepth: 1,
            needsFullDiskAccess: false,
            skipSegmentNames: [],
            leaves: feishuSDKLeaves
        ),
        WildcardRootSpec(
            app: .feishu,
            rootRelative: "Library/Application Support/Feishu/sdk_storage",
            wildcardDepth: 1,
            needsFullDiskAccess: false,
            skipSegmentNames: [],
            leaves: feishuSDKLeaves
        ),
        WildcardRootSpec(
            app: .feishu,
            rootRelative: "Library/Containers/com.electron.lark/Data/Library/Application Support/LarkShell/sdk_storage",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            leaves: feishuSDKLeaves
        )
    ]

    struct Match: Equatable, Sendable {
        let app: ChatAppKind
        let targetFolder: String
        let isExactTarget: Bool
    }

    /// True when `relativePath` contains any forbidden database, sidecar, credential, or login segment.
    static func containsForbiddenSegment(_ relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        if lower.contains("/postbox/db") || lower.hasPrefix("postbox/db") { return true }
        let parts = lower.split(separator: "/")
        for part in parts {
            let segment = String(part)
            if forbiddenSegments.contains(segment) { return true }
            if forbiddenFileSuffixes.contains(where: { segment.hasSuffix($0) }) { return true }
        }
        return false
    }

    /// Pure text match of `path` against all chat app cache/log rules.
    /// Returns `nil` when `path` is outside every rule or contains a forbidden segment.
    static func match(_ path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> Match? {
        guard let separator = PathContainment.separatorIndex(after: home, in: path) else { return nil }
        let relative = String(path[path.utf8.index(after: separator)...])
        guard !relative.isEmpty, !containsForbiddenSegment(relative) else { return nil }

        for spec in fixedRootSpecs {
            let prefix = spec.rootRelative + "/"
            guard relative.hasPrefix(prefix) else { continue }
            let rest = String(relative.dropFirst(prefix.count))
            for leaf in spec.leaves {
                if rest == leaf || rest.hasPrefix(leaf + "/") {
                    let targetFolder = "\(home)/\(spec.rootRelative)/\(leaf)"
                    return Match(
                        app: spec.app,
                        targetFolder: targetFolder,
                        isExactTarget: rest == leaf
                    )
                }
            }
        }

        for spec in wildcardRootSpecs {
            let prefix = spec.rootRelative + "/"
            guard relative.hasPrefix(prefix) else { continue }
            let rest = String(relative.dropFirst(prefix.count))
            let parts = rest.split(separator: "/").map(String.init)
            guard parts.count > spec.wildcardDepth else { continue }
            let variableParts = parts.prefix(spec.wildcardDepth)
            guard variableParts.allSatisfy({ segment in
                !segment.isEmpty
                    && !segment.hasPrefix(".")
                    && !spec.skipSegmentNames.contains(segment.lowercased())
            }) else { continue }

            let tail = parts.dropFirst(spec.wildcardDepth).joined(separator: "/")
            for leaf in spec.leaves {
                if tail == leaf || tail.hasPrefix(leaf + "/") {
                    let varPath = variableParts.joined(separator: "/")
                    let targetFolder = "\(home)/\(spec.rootRelative)/\(varPath)/\(leaf)"
                    return Match(
                        app: spec.app,
                        targetFolder: targetFolder,
                        isExactTarget: tail == leaf
                    )
                }
            }
        }

        return nil
    }

    static func isWhitelistedPath(_ path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> Bool {
        match(path, home: home) != nil
    }

    /// The exact target folder for symlink checking (`DeletionSafetyPolicy.shapeMatchedFolder`).
    static func matchedFolder(containing path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> String? {
        match(path, home: home)?.targetFolder
    }

    /// True when `path` is exactly one of the leaf chat target folders (emptied entry by entry).
    static func isChatAppTargetDirectory(_ path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> Bool {
        match(path, home: home)?.isExactTarget == true
    }

    /// Safety tier for paths allowed by this policy: always `.safe` (caches and logs only).
    static func safetyLevel(for path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> SafetyLevel? {
        match(path, home: home) != nil ? .safe : nil
    }

    /// Owning chat app for paths managed by this policy only.
    /// Does NOT claim Purge's existing native Telegram media cache rule.
    static func owningChatApp(for path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> ChatAppKind? {
        match(path, home: home)?.app
    }

    /// Returns the lowercased bundle IDs of currently running applications.
    static func liveRunningBundleIDs() -> Set<String> {
        #if canImport(AppKit)
        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let id = app.bundleIdentifier, !id.isEmpty else { return nil }
            return id.lowercased()
        })
        #else
        return []
        #endif
    }

    /// Walks `url` without following symlinks and returns `true` if `url` itself
    /// is a symlink, cannot be read, or contains any symlink or forbidden database,
    /// sidecar, cookie, or login entry anywhere beneath it.
    static func entryContainsProtectedContent(
        _ url: URL,
        home: String = DeletionSafetyPolicy.cachedHomePath
    ) -> Bool {
        let fm = FileManager.default
        let stdHome = URL(fileURLWithPath: home).standardizedFileURL.path
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]

        guard let rootValues = try? url.resourceValues(forKeys: keys) else {
            return true
        }
        if rootValues.isSymbolicLink == true {
            return true
        }
        guard rootValues.isDirectory == true else {
            return false
        }

        var stack: [URL] = [url]
        while let current = stack.popLast() {
            guard let children = try? fm.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: Array(keys),
                options: []
            ) else {
                return true
            }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: keys) else {
                    return true
                }
                if values.isSymbolicLink == true {
                    return true
                }
                let childPath = child.standardizedFileURL.path
                guard let separator = PathContainment.separatorIndex(after: stdHome, in: childPath) else {
                    return true
                }
                let relative = String(childPath[childPath.utf8.index(after: separator)...])
                if containsForbiddenSegment(relative) {
                    return true
                }
                if values.isDirectory == true {
                    stack.append(child)
                }
            }
        }
        return false
    }

    /// Refuses scanning or deleting a chat app target while its owning app is running.
    /// When `inspectSubtree` is true and `url` is an entry inside a target directory,
    /// also inspects its contents so protected files, cookies, or database sidecars
    /// nested inside a subdirectory can never be moved whole.
    static func refusesDeletion(
        _ url: URL,
        home: String = DeletionSafetyPolicy.cachedHomePath,
        runningBundleIDs: Set<String>? = nil,
        inspectSubtree: Bool = !Thread.isMainThread
    ) -> Bool {
        let path = url.standardizedFileURL.path
        guard let matched = match(path, home: home) else { return false }
        let running = runningBundleIDs ?? liveRunningBundleIDs()
        if !matched.app.bundleIDs.isDisjoint(with: running) {
            return true
        }
        if inspectSubtree && !matched.isExactTarget {
            return entryContainsProtectedContent(url, home: home)
        }
        return false
    }

    /// Discovers existing, accessible chat app cache and log directories under `home`.
    /// Never follows symlinks and never enters folders owned by a currently running chat app.
    static func discoverTargets(
        home: URL,
        access: ScanAccess,
        runningBundleIDs: Set<String>? = nil
    ) -> [ChatCacheTarget] {
        let homePath = home.standardizedFileURL.path
        let running = runningBundleIDs ?? liveRunningBundleIDs()
        var targets: [ChatCacheTarget] = []
        var seen: Set<String> = []

        func appendIfValid(app: ChatAppKind, url: URL) {
            let std = url.standardizedFileURL
            let path = std.path
            guard seen.insert(path).inserted else { return }
            guard ProtectedLocations.isReadable(std, access: access) else { return }
            guard isRealDirectory(std) else { return }
            guard match(path, home: homePath) != nil else { return }
            guard !PathContainment.reachesThroughLink(path, home: homePath) else { return }
            targets.append(ChatCacheTarget(
                app: app,
                url: std,
                explanationKey: app.explanationKey
            ))
        }

        for spec in fixedRootSpecs where access == .full || !spec.needsFullDiskAccess {
            guard spec.app.bundleIDs.isDisjoint(with: running) else { continue }
            let rootURL = home.appendingPathComponent(spec.rootRelative, isDirectory: true)
            guard ProtectedLocations.isReadable(rootURL, access: access), isRealDirectory(rootURL) else { continue }
            for leaf in spec.leaves {
                let candidate = rootURL.appendingPathComponent(leaf, isDirectory: true)
                appendIfValid(app: spec.app, url: candidate)
            }
        }

        for spec in wildcardRootSpecs where access == .full || !spec.needsFullDiskAccess {
            guard spec.app.bundleIDs.isDisjoint(with: running) else { continue }
            let rootURL = home.appendingPathComponent(spec.rootRelative, isDirectory: true)
            guard ProtectedLocations.isReadable(rootURL, access: access), isRealDirectory(rootURL) else { continue }

            var level = [rootURL]
            for _ in 0..<spec.wildcardDepth {
                var next: [URL] = []
                for parent in level {
                    guard let children = try? FileManager.default.contentsOfDirectory(
                        at: parent,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                        options: [.skipsHiddenFiles]
                    ) else { continue }
                    for child in children {
                        let name = child.lastPathComponent
                        guard !name.hasPrefix("."),
                              !spec.skipSegmentNames.contains(name.lowercased()),
                              isRealDirectory(child) else { continue }
                        next.append(child)
                    }
                }
                level = next
                if level.isEmpty { break }
            }

            for base in level {
                for leaf in spec.leaves {
                    let candidate = base.appendingPathComponent(leaf, isDirectory: true)
                    appendIfValid(app: spec.app, url: candidate)
                }
            }
        }

        return targets
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
