import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Strict allowlist and safety gate for chat app caches, media, and received files
/// (WeChat 3.x/4.x, WeCom, QQ/QQ NT, DingTalk, Feishu/Lark, Telegram Desktop,
/// iMe Desktop, Discord, and Slack).
///
/// Rules enforced here:
/// - Message databases, credentials, cookies, and login state are NEVER matched
///   and explicitly rejected even if nested under an allowed name.
/// - Only `.cache` folders are `.safe`; `.media` and `.files` are always `.medium`
///   (Check First) because expired items may not re-download from the server.
/// - Target directories are emptied entry by entry (`shouldDeleteContentsOnly`),
///   leaving the app's own folder structure intact.
/// - Every path is refused while its owning chat app is running, both during
///   discovery and again right before `FileDeleter` moves anything to Trash.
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
        ".sqlite",
        ".sqlite3",
        ".sqlite-wal",
        ".sqlite-shm"
    ]

    private struct RelativeRule {
        let leaf: String
        let bucket: ChatCacheBucket
    }

    private struct FixedRootSpec {
        let app: ChatAppKind
        let rootRelative: String
        let needsFullDiskAccess: Bool
        let rules: [RelativeRule]
    }

    /// Fixed-depth target specs relative to `home`.
    private static let fixedRootSpecs: [FixedRootSpec] = [
        // WeChat shared group cache
        FixedRootSpec(
            app: .wechat,
            rootRelative: "Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat",
            needsFullDiskAccess: true,
            rules: [RelativeRule(leaf: "Caches", bucket: .cache)]
        ),
        // WeChat sandbox container cache (covered by container rule too, included for app ownership)
        FixedRootSpec(
            app: .wechat,
            rootRelative: "Library/Containers/com.tencent.xinWeChat/Data/Library",
            needsFullDiskAccess: true,
            rules: [RelativeRule(leaf: "Caches", bucket: .cache)]
        ),
        // WeCom sandbox container caches
        FixedRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.WeWorkMac/Data/Library",
            needsFullDiskAccess: true,
            rules: [RelativeRule(leaf: "Caches", bucket: .cache)]
        ),
        FixedRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.MacWXWork/Data/Library",
            needsFullDiskAccess: true,
            rules: [RelativeRule(leaf: "Caches", bucket: .cache)]
        ),
        // QQ container cache
        FixedRootSpec(
            app: .qq,
            rootRelative: "Library/Containers/com.tencent.qq/Data/Library",
            needsFullDiskAccess: true,
            rules: [RelativeRule(leaf: "Caches", bucket: .cache)]
        ),
        // DingTalk (Application Support & Caches)
        FixedRootSpec(
            app: .dingtalk,
            rootRelative: "Library/Application Support/DingTalkMac",
            needsFullDiskAccess: false,
            rules: [
                RelativeRule(leaf: "Logs", bucket: .cache),
                RelativeRule(leaf: "temp", bucket: .cache),
                RelativeRule(leaf: "web_cache", bucket: .cache),
                RelativeRule(leaf: "ImageCache", bucket: .media),
                RelativeRule(leaf: "VideoCache", bucket: .media),
                RelativeRule(leaf: "FileCache", bucket: .files)
            ]
        ),
        FixedRootSpec(
            app: .dingtalk,
            rootRelative: "Library/Caches/DingTalk",
            needsFullDiskAccess: false,
            rules: [
                RelativeRule(leaf: "Cache", bucket: .cache),
                RelativeRule(leaf: "GPUCache", bucket: .cache),
                RelativeRule(leaf: "Code Cache", bucket: .cache),
                RelativeRule(leaf: "Logs", bucket: .cache),
                RelativeRule(leaf: "temp", bucket: .cache),
                RelativeRule(leaf: "web_cache", bucket: .cache),
                RelativeRule(leaf: "ImageCache", bucket: .media),
                RelativeRule(leaf: "VideoCache", bucket: .media),
                RelativeRule(leaf: "FileCache", bucket: .files)
            ]
        ),
        FixedRootSpec(
            app: .dingtalk,
            rootRelative: "Library/Containers/com.dingtalk.mac/Data/Library/Caches",
            needsFullDiskAccess: true,
            rules: [
                RelativeRule(leaf: "Cache", bucket: .cache),
                RelativeRule(leaf: "GPUCache", bucket: .cache),
                RelativeRule(leaf: "Code Cache", bucket: .cache),
                RelativeRule(leaf: "Logs", bucket: .cache),
                RelativeRule(leaf: "temp", bucket: .cache),
                RelativeRule(leaf: "web_cache", bucket: .cache),
                RelativeRule(leaf: "ImageCache", bucket: .media),
                RelativeRule(leaf: "VideoCache", bucket: .media),
                RelativeRule(leaf: "FileCache", bucket: .files)
            ]
        ),
        FixedRootSpec(
            app: .dingtalk,
            rootRelative: "Library/Containers/com.alibaba.DingTalkMac/Data/Library/Caches",
            needsFullDiskAccess: true,
            rules: [
                RelativeRule(leaf: "Cache", bucket: .cache),
                RelativeRule(leaf: "GPUCache", bucket: .cache),
                RelativeRule(leaf: "Code Cache", bucket: .cache),
                RelativeRule(leaf: "Logs", bucket: .cache),
                RelativeRule(leaf: "temp", bucket: .cache),
                RelativeRule(leaf: "web_cache", bucket: .cache),
                RelativeRule(leaf: "ImageCache", bucket: .media),
                RelativeRule(leaf: "VideoCache", bucket: .media),
                RelativeRule(leaf: "FileCache", bucket: .files)
            ]
        ),
        // Feishu / Lark non-SDK logs and web cache
        FixedRootSpec(
            app: .feishu,
            rootRelative: "Library/Application Support/LarkShell",
            needsFullDiskAccess: false,
            rules: [
                RelativeRule(leaf: "logs", bucket: .cache),
                RelativeRule(leaf: "web_cache", bucket: .cache)
            ]
        ),
        FixedRootSpec(
            app: .feishu,
            rootRelative: "Library/Application Support/Feishu",
            needsFullDiskAccess: false,
            rules: [
                RelativeRule(leaf: "logs", bucket: .cache),
                RelativeRule(leaf: "web_cache", bucket: .cache)
            ]
        ),
        FixedRootSpec(
            app: .feishu,
            rootRelative: "Library/Containers/com.electron.lark/Data/Library/Application Support/LarkShell",
            needsFullDiskAccess: true,
            rules: [
                RelativeRule(leaf: "logs", bucket: .cache),
                RelativeRule(leaf: "web_cache", bucket: .cache)
            ]
        ),
        // Telegram Desktop (non-MAS) & iMe Desktop — never touches tdata/key_datas
        FixedRootSpec(
            app: .telegram,
            rootRelative: "Library/Application Support/Telegram Desktop/tdata",
            needsFullDiskAccess: false,
            rules: [
                RelativeRule(leaf: "user_data/cache", bucket: .cache),
                RelativeRule(leaf: "user_data/media_cache", bucket: .media),
                RelativeRule(leaf: "dumps", bucket: .cache)
            ]
        ),
        FixedRootSpec(
            app: .ime,
            rootRelative: "Library/Application Support/iMe Desktop/tdata",
            needsFullDiskAccess: false,
            rules: [
                RelativeRule(leaf: "user_data/cache", bucket: .cache),
                RelativeRule(leaf: "user_data/media_cache", bucket: .media),
                RelativeRule(leaf: "dumps", bucket: .cache)
            ]
        ),
        // Discord & Slack logs (Chromium caches are already found by applicationSupportCacheItems)
        FixedRootSpec(
            app: .discord,
            rootRelative: "Library/Application Support/discord",
            needsFullDiskAccess: false,
            rules: [RelativeRule(leaf: "logs", bucket: .cache)]
        ),
        FixedRootSpec(
            app: .slack,
            rootRelative: "Library/Application Support/Slack",
            needsFullDiskAccess: false,
            rules: [RelativeRule(leaf: "logs", bucket: .cache)]
        )
    ]

    private struct WildcardRootSpec {
        let app: ChatAppKind
        let rootRelative: String
        let wildcardDepth: Int // number of variable segments (account / version / corp / uid)
        let needsFullDiskAccess: Bool
        let skipSegmentNames: Set<String>
        let rules: [RelativeRule]
    }

    private static let wechat4Rules: [RelativeRule] = [
        RelativeRule(leaf: "cache", bucket: .cache),
        RelativeRule(leaf: "temp", bucket: .cache),
        RelativeRule(leaf: "log", bucket: .cache),
        RelativeRule(leaf: "msg/video", bucket: .media),
        RelativeRule(leaf: "msg/image", bucket: .media),
        RelativeRule(leaf: "msg/pic", bucket: .media),
        RelativeRule(leaf: "msg/attach", bucket: .files),
        RelativeRule(leaf: "msg/file", bucket: .files)
    ]

    private static let wechat3Rules: [RelativeRule] = [
        RelativeRule(leaf: "Avatar", bucket: .cache),
        RelativeRule(leaf: "Cache", bucket: .cache),
        RelativeRule(leaf: "Temp", bucket: .cache),
        RelativeRule(leaf: "Log", bucket: .cache),
        RelativeRule(leaf: "Stickers", bucket: .cache),
        RelativeRule(leaf: "WebView", bucket: .cache),
        RelativeRule(leaf: "Message/MessageTemp", bucket: .media)
    ]

    private static let wecomProfileRules: [RelativeRule] = [
        RelativeRule(leaf: "Caches/Temp", bucket: .cache),
        RelativeRule(leaf: "Caches/Thumb", bucket: .cache),
        RelativeRule(leaf: "Caches/Emotion", bucket: .cache),
        RelativeRule(leaf: "Caches/Avator", bucket: .cache),
        RelativeRule(leaf: "Caches/Image", bucket: .media),
        RelativeRule(leaf: "Caches/Video", bucket: .media),
        RelativeRule(leaf: "Caches/Voice", bucket: .media),
        RelativeRule(leaf: "Caches/File", bucket: .files)
    ]

    private static let wecomCorpRules: [RelativeRule] = [
        RelativeRule(leaf: "Cache", bucket: .cache),
        RelativeRule(leaf: "Temp", bucket: .cache),
        RelativeRule(leaf: "Log", bucket: .cache),
        RelativeRule(leaf: "Image", bucket: .media),
        RelativeRule(leaf: "Video", bucket: .media),
        RelativeRule(leaf: "File", bucket: .files)
    ]

    private static let qqAccountRules: [RelativeRule] = [
        RelativeRule(leaf: "nt_qq/nt_data/Cache", bucket: .cache),
        RelativeRule(leaf: "nt_qq/nt_data/Thumb", bucket: .cache),
        RelativeRule(leaf: "nt_qq/nt_data/Emoji", bucket: .cache),
        RelativeRule(leaf: "nt_qq/nt_data/Pic", bucket: .media),
        RelativeRule(leaf: "nt_qq/nt_data/Video", bucket: .media),
        RelativeRule(leaf: "nt_qq/nt_data/Ptt", bucket: .media),
        RelativeRule(leaf: "nt_qq/nt_data/File", bucket: .files),
        RelativeRule(leaf: "nt_qq_global/nt_temp", bucket: .cache),
        RelativeRule(leaf: "nt_qq_global/Cache", bucket: .cache),
        RelativeRule(leaf: "nt_qq_global/Logs", bucket: .cache),
        RelativeRule(leaf: "Cache", bucket: .cache),
        RelativeRule(leaf: "Temp", bucket: .cache),
        RelativeRule(leaf: "Image", bucket: .media),
        RelativeRule(leaf: "Video", bucket: .media),
        RelativeRule(leaf: "FileRecv", bucket: .files)
    ]

    private static let feishuSDKRules: [RelativeRule] = [
        RelativeRule(leaf: "cache", bucket: .cache),
        RelativeRule(leaf: "log", bucket: .cache),
        RelativeRule(leaf: "image", bucket: .media),
        RelativeRule(leaf: "video", bucket: .media),
        RelativeRule(leaf: "file", bucket: .files)
    ]

    private static let wildcardRootSpecs: [WildcardRootSpec] = [
        WildcardRootSpec(
            app: .wechat,
            rootRelative: "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: ["all_users", "backup", "wmpf", "login"],
            rules: wechat4Rules
        ),
        WildcardRootSpec(
            app: .wechat,
            rootRelative: "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat",
            wildcardDepth: 2,
            needsFullDiskAccess: true,
            skipSegmentNames: ["all users"],
            rules: wechat3Rules
        ),
        WildcardRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            rules: wecomProfileRules
        ),
        WildcardRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.MacWXWork/Data/Documents/Profiles",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            rules: wecomProfileRules
        ),
        WildcardRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.WeWorkMac/Data/Library/Application Support/WXWork/Data",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            rules: wecomCorpRules
        ),
        WildcardRootSpec(
            app: .wecom,
            rootRelative: "Library/Containers/com.tencent.MacWXWork/Data/Library/Application Support/WXWork/Data",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            rules: wecomCorpRules
        ),
        WildcardRootSpec(
            app: .qq,
            rootRelative: "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            rules: qqAccountRules
        ),
        WildcardRootSpec(
            app: .feishu,
            rootRelative: "Library/Application Support/LarkShell/sdk_storage",
            wildcardDepth: 1,
            needsFullDiskAccess: false,
            skipSegmentNames: [],
            rules: feishuSDKRules
        ),
        WildcardRootSpec(
            app: .feishu,
            rootRelative: "Library/Application Support/Feishu/sdk_storage",
            wildcardDepth: 1,
            needsFullDiskAccess: false,
            skipSegmentNames: [],
            rules: feishuSDKRules
        ),
        WildcardRootSpec(
            app: .feishu,
            rootRelative: "Library/Containers/com.electron.lark/Data/Library/Application Support/LarkShell/sdk_storage",
            wildcardDepth: 1,
            needsFullDiskAccess: true,
            skipSegmentNames: [],
            rules: feishuSDKRules
        )
    ]

    struct Match: Equatable, Sendable {
        let app: ChatAppKind
        let bucket: ChatCacheBucket
        let targetFolder: String
        let isExactTarget: Bool
    }

    /// True when `path` contains any forbidden database, credential, or login segment.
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

    /// Pure text match of `path` against all chat app target rules.
    /// Returns `nil` when `path` is outside every rule or contains a forbidden segment.
    static func match(_ path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> Match? {
        guard let separator = PathContainment.separatorIndex(after: home, in: path) else { return nil }
        let relative = String(path[path.utf8.index(after: separator)...])
        guard !relative.isEmpty, !containsForbiddenSegment(relative) else { return nil }

        for spec in fixedRootSpecs {
            let prefix = spec.rootRelative + "/"
            guard relative.hasPrefix(prefix) else { continue }
            let rest = String(relative.dropFirst(prefix.count))
            for rule in spec.rules {
                if rest == rule.leaf || rest.hasPrefix(rule.leaf + "/") {
                    let targetFolder = "\(home)/\(spec.rootRelative)/\(rule.leaf)"
                    return Match(
                        app: spec.app,
                        bucket: rule.bucket,
                        targetFolder: targetFolder,
                        isExactTarget: rest == rule.leaf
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
            for rule in spec.rules {
                if tail == rule.leaf || tail.hasPrefix(rule.leaf + "/") {
                    let varPath = variableParts.joined(separator: "/")
                    let targetFolder = "\(home)/\(spec.rootRelative)/\(varPath)/\(rule.leaf)"
                    return Match(
                        app: spec.app,
                        bucket: rule.bucket,
                        targetFolder: targetFolder,
                        isExactTarget: tail == rule.leaf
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

    /// Safety tier determined purely by bucket: `.cache` -> `.safe`, `.media`/`.files` -> `.medium`.
    static func safetyLevel(for path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> SafetyLevel? {
        match(path, home: home)?.bucket.safetyLevel
    }

    /// Owning chat app for any path managed by this policy or Purge's existing Telegram media rule.
    static func owningChatApp(for path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> ChatAppKind? {
        if let matched = match(path, home: home) {
            return matched.app
        }
        let telegramRoot = "\(home)/\(CacheDiscoveryPaths.telegramGroupContainerRelative)/"
        if path.hasPrefix(telegramRoot) {
            return .telegram
        }
        return nil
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

    /// Chat apps currently running on this Mac.
    static func runningChatApps(runningBundleIDs: Set<String>? = nil) -> [ChatAppKind] {
        let running = runningBundleIDs ?? liveRunningBundleIDs()
        return ChatAppKind.allCases.filter { !$0.bundleIDs.isDisjoint(with: running) }
    }

    /// Refuses scanning or deleting a chat app target while its owning app is running.
    static func refusesDeletion(
        _ url: URL,
        home: String = DeletionSafetyPolicy.cachedHomePath,
        runningBundleIDs: Set<String>? = nil
    ) -> Bool {
        let path = url.standardizedFileURL.path
        guard let app = owningChatApp(for: path, home: home) else { return false }
        let running = runningBundleIDs ?? liveRunningBundleIDs()
        return !app.bundleIDs.isDisjoint(with: running)
    }

    /// Discovers existing, accessible chat app cache/media/file directories under `home`.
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

        func appendIfValid(app: ChatAppKind, bucket: ChatCacheBucket, url: URL) {
            let std = url.standardizedFileURL
            let path = std.path
            guard seen.insert(path).inserted else { return }
            guard ProtectedLocations.isReadable(std, access: access) else { return }
            guard isRealDirectory(std) else { return }
            guard match(path, home: homePath) != nil else { return }
            guard !PathContainment.reachesThroughLink(path, home: homePath) else { return }
            targets.append(ChatCacheTarget(
                app: app,
                bucket: bucket,
                url: std,
                explanationKey: app.explanationKey(for: bucket),
                headline: "\(app.displayName) \(bucket.headlineSuffix)"
            ))
        }

        for spec in fixedRootSpecs where access == .full || !spec.needsFullDiskAccess {
            guard spec.app.bundleIDs.isDisjoint(with: running) else { continue }
            let rootURL = home.appendingPathComponent(spec.rootRelative, isDirectory: true)
            guard ProtectedLocations.isReadable(rootURL, access: access), isRealDirectory(rootURL) else { continue }
            for rule in spec.rules {
                let candidate = rootURL.appendingPathComponent(rule.leaf, isDirectory: true)
                appendIfValid(app: spec.app, bucket: rule.bucket, url: candidate)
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
                for rule in spec.rules {
                    let candidate = base.appendingPathComponent(rule.leaf, isDirectory: true)
                    appendIfValid(app: spec.app, bucket: rule.bucket, url: candidate)
                }
            }
        }

        return targets
    }

    /// True when `item` belongs to a messaging/chat app (either discovered by
    /// `ChatAppScanPolicy` or classified with `CacheKind.messaging` in `explanations.json`).
    static func isChatAppCacheItem(_ item: CacheItem, home: String = DeletionSafetyPolicy.cachedHomePath) -> Bool {
        if let key = item.definitionKey,
           let record = ExplanationDatabase.matchBundledDatabase(folderName: key),
           record.cacheKind == .messaging {
            return true
        }
        return item.locations.contains { owningChatApp(for: $0.path.standardizedFileURL.path, home: home) != nil }
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
