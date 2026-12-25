import Foundation
import Testing
@testable import Purge

@Suite("ChatAppScanPolicy")
struct ChatAppScanPolicyTests {
    private let home = "/Users/tester"

    private func makeTempHome() throws -> (base: URL, home: URL) {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("chat-policy-\(UUID().uuidString)", isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        return (base, home)
    }

    @Test("Allows cache and media paths for all 9 chat apps with correct safety tiers")
    func allowsChatAppTargetsWithCorrectTiers() {
        let cases: [(relative: String, app: ChatAppKind, level: SafetyLevel)] = [
            ("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/cache", .wechat, .safe),
            ("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/msg/image", .wechat, .medium),
            ("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/msg/file", .wechat, .medium),
            ("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/Avatar", .wechat, .safe),
            ("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/Message/MessageTemp", .wechat, .medium),
            ("Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat/Caches", .wechat, .safe),
            ("Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/Temp", .wecom, .safe),
            ("Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/Video", .wecom, .medium),
            ("Library/Containers/com.tencent.MacWXWork/Data/Library/Application Support/WXWork/Data/corp1/File", .wecom, .medium),
            ("Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Cache", .qq, .safe),
            ("Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Pic", .qq, .medium),
            ("Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/File", .qq, .medium),
            ("Library/Application Support/DingTalkMac/Logs", .dingtalk, .safe),
            ("Library/Application Support/DingTalkMac/ImageCache", .dingtalk, .medium),
            ("Library/Caches/DingTalk/FileCache", .dingtalk, .medium),
            ("Library/Application Support/LarkShell/logs", .feishu, .safe),
            ("Library/Application Support/LarkShell/sdk_storage/uid1/cache", .feishu, .safe),
            ("Library/Application Support/Feishu/sdk_storage/uid1/video", .feishu, .medium),
            ("Library/Containers/com.electron.lark/Data/Library/Application Support/LarkShell/sdk_storage/uid1/file", .feishu, .medium),
            ("Library/Application Support/Telegram Desktop/tdata/user_data/cache", .telegram, .safe),
            ("Library/Application Support/Telegram Desktop/tdata/user_data/media_cache", .telegram, .medium),
            ("Library/Application Support/iMe Desktop/tdata/dumps", .ime, .safe),
            ("Library/Application Support/iMe Desktop/tdata/user_data/media_cache", .ime, .medium),
            ("Library/Application Support/discord/logs", .discord, .safe),
            ("Library/Application Support/Slack/logs", .slack, .safe)
        ]

        for entry in cases {
            let full = "\(home)/\(entry.relative)"
            let matched = ChatAppScanPolicy.match(full, home: home)
            #expect(matched != nil, "Expected allow for \(entry.relative)")
            #expect(matched?.app == entry.app, "Wrong app for \(entry.relative)")
            #expect(ChatAppScanPolicy.safetyLevel(for: full, home: home) == entry.level, "Wrong tier for \(entry.relative)")
            #expect(ChatAppScanPolicy.isChatAppTargetDirectory(full, home: home), "Expected exact target for \(entry.relative)")
            #expect(DeletionSafetyPolicy.shapeMatchedFolder(containing: full, home: home) == full, "Missing shape guard for \(entry.relative)")
        }
    }

    @Test("Never allows chat databases, credentials, cookies, or skipped account folders")
    func refusesDatabasesAndCredentials() {
        let forbidden: [String] = [
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/db_storage/message.db",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/cache/msg_0.db",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/backup/cache",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/all_users/cache",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/login/cache",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_db",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Cache/chat.sqlite",
            "Library/Application Support/Telegram Desktop/tdata/key_datas",
            "Library/Application Support/iMe Desktop/tdata/key_datas",
            "Library/Application Support/discord/Local Storage",
            "Library/Application Support/Slack/Cookies",
            "Library/Application Support/LarkShell/sdk_storage/uid1/cache/local.db-wal"
        ]

        for relative in forbidden {
            let full = "\(home)/\(relative)"
            #expect(ChatAppScanPolicy.match(full, home: home) == nil, "Must refuse \(relative)")
        }
    }

    @Test("Refuses targets while owning chat app is running")
    func refusesWhenOwningAppIsRunning() {
        let wechatCache = URL(fileURLWithPath: "\(home)/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_1/cache")
        let qqMedia = URL(fileURLWithPath: "\(home)/Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/123/nt_qq/nt_data/Pic")
        let feishuLogs = URL(fileURLWithPath: "\(home)/Library/Application Support/LarkShell/logs")

        #expect(ChatAppScanPolicy.refusesDeletion(wechatCache, home: home, runningBundleIDs: ["com.tencent.xinwechat"]))
        #expect(!ChatAppScanPolicy.refusesDeletion(wechatCache, home: home, runningBundleIDs: ["com.tencent.qq"]))
        #expect(ChatAppScanPolicy.refusesDeletion(qqMedia, home: home, runningBundleIDs: ["com.tencent.qq"]))
        #expect(ChatAppScanPolicy.refusesDeletion(feishuLogs, home: home, runningBundleIDs: ["com.bytedance.feishu"]))
        #expect(!ChatAppScanPolicy.refusesDeletion(feishuLogs, home: home, runningBundleIDs: []))
    }

    @Test("Discovery skips symlinks and running apps and separates limited vs full access")
    func discoveryRespectsSymlinksAccessAndRunningState() throws {
        let fm = FileManager.default
        let (base, tempHome) = try makeTempHome()
        defer { try? fm.removeItem(at: base) }

        let dingLogs = tempHome.appendingPathComponent("Library/Application Support/DingTalkMac/Logs", isDirectory: true)
        let wechatCache = tempHome.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/acc1/cache", isDirectory: true)
        let external = base.appendingPathComponent("external", isDirectory: true)
        let discordRoot = tempHome.appendingPathComponent("Library/Application Support/discord", isDirectory: true)
        try fm.createDirectory(at: dingLogs, withIntermediateDirectories: true)
        try fm.createDirectory(at: wechatCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        try fm.createDirectory(at: discordRoot, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: discordRoot.appendingPathComponent("logs"), withDestinationURL: external)

        let limited = ChatAppScanPolicy.discoverTargets(home: tempHome, access: .limited, runningBundleIDs: [])
        #expect(limited.contains { $0.url.standardizedFileURL.path == dingLogs.standardizedFileURL.path })
        #expect(!limited.contains { $0.app == .wechat })
        #expect(!limited.contains { $0.app == .discord })

        let full = ChatAppScanPolicy.discoverTargets(home: tempHome, access: .full, runningBundleIDs: [])
        #expect(full.contains { $0.url.standardizedFileURL.path == wechatCache.standardizedFileURL.path })
        #expect(!full.contains { $0.app == .discord })

        let wechatRunning = ChatAppScanPolicy.discoverTargets(home: tempHome, access: .full, runningBundleIDs: ["com.tencent.xinwechat"])
        #expect(!wechatRunning.contains { $0.app == .wechat })

        #expect(DeletionSafetyPolicy.shapeLinkRefusesDeletion(
            standardizedPath: discordRoot.appendingPathComponent("logs").standardizedFileURL.path,
            home: tempHome.path
        ))
    }

    @Test("SafetyTierList never classifies chat media or files as safe")
    func mediaAndFilesAreNeverSafe() {
        let mediaPaths = [
            "\(DeletionSafetyPolicy.cachedHomePath)/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/acc1/msg/image",
            "\(DeletionSafetyPolicy.cachedHomePath)/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/acc1/msg/attach",
            "\(DeletionSafetyPolicy.cachedHomePath)/Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/123/nt_qq/nt_data/Video",
            "\(DeletionSafetyPolicy.cachedHomePath)/Library/Application Support/LarkShell/sdk_storage/u1/file",
            "\(DeletionSafetyPolicy.cachedHomePath)/Library/Application Support/Telegram Desktop/tdata/user_data/media_cache"
        ]
        for path in mediaPaths {
            let level = SafetyTierList.evaluate(folderName: "Cache", path: URL(fileURLWithPath: path))
            #expect(level == .medium, "Expected Check First (.medium) for \(path), got \(String(describing: level))")
        }
    }
}
