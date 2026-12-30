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

    @Test("Allows cache and log paths for all 8 chat apps, Check First where they hold pictures from chats")
    func allowsChatAppTargets() {
        let cases: [(relative: String, app: ChatAppKind, row: ChatCacheRow)] = [
            ("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/cache", .wechat, .wechatCache),
            ("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/log", .wechat, .wechatLogs),
            ("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/Avatar", .wechat, .wechatCache),
            ("Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/Cache", .wechat, .wechatCache),
            ("Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat/Caches", .wechat, .wechatCache),
            ("Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/Thumb", .wecom, .wecomThumbnails),
            ("Library/Containers/com.tencent.MacWXWork/Data/Library/Application Support/WXWork/Data/corp1/Log", .wecom, .wecomCache),
            ("Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Cache", .qq, .qqCache),
            ("Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Thumb", .qq, .qqThumbnails),
            ("Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq_global/Logs", .qq, .qqCache),
            ("Library/Application Support/DingTalkMac/Logs", .dingtalk, .dingtalkLogs),
            ("Library/Application Support/LarkShell/logs", .feishu, .feishuCache),
            ("Library/Application Support/LarkShell/sdk_storage/uid1/cache", .feishu, .feishuCache),
            ("Library/Application Support/Feishu/sdk_storage/uid1/log", .feishu, .feishuCache),
            ("Library/Containers/com.electron.lark/Data/Library/Application Support/LarkShell/sdk_storage/uid1/cache", .feishu, .feishuCache),
            ("Library/Application Support/Telegram Desktop/tdata/user_data/cache", .telegram, .telegramCache),
            ("Library/Application Support/Telegram Desktop/tdata/dumps", .telegram, .telegramCache),
            ("Library/Application Support/discord/logs", .discord, .discordLogs),
            ("Library/Application Support/Slack/logs", .slack, .slackLogs)
        ]

        for entry in cases {
            let full = "\(home)/\(entry.relative)"
            let matched = ChatAppScanPolicy.match(full, home: home)
            #expect(matched != nil, "Expected allow for \(entry.relative)")
            #expect(matched?.app == entry.app, "Wrong app for \(entry.relative)")
            #expect(matched?.row == entry.row, "Wrong row for \(entry.relative)")
            #expect(ChatAppScanPolicy.safetyLevel(for: full, home: home) == entry.row.safetyLevel, "Wrong level for \(entry.relative)")
            #expect(ChatAppScanPolicy.isChatAppTargetDirectory(full, home: home), "Expected exact target for \(entry.relative)")
            #expect(DeletionSafetyPolicy.shapeMatchedFolder(containing: full, home: home) == full, "Missing shape guard for \(entry.relative)")
        }
    }

    @Test("Excludes media, files, stickers, WebView, iMe, databases, sidecars, and credentials")
    func refusesExcludedAndSensitivePaths() {
        let forbidden: [String] = [
            // Excluded media / received files / user-saved stickers / WebView / unverified iMe
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/msg/image",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/msg/video",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/msg/file",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/msg/attach",
            "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/Stickers",
            "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/WebView",
            "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/WebView/Default",
            "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/WebView/Default/Cookies",
            "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/Message/MessageTemp",
            "Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/Emotion",
            "Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/Image",
            "Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/Video",
            "Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/File",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Emoji",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Pic",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/File",
            "Library/Application Support/DingTalkMac/ImageCache",
            "Library/Caches/DingTalk/FileCache",
            "Library/Application Support/LarkShell/sdk_storage/uid1/video",
            "Library/Application Support/LarkShell/sdk_storage/uid1/file",
            "Library/Application Support/Telegram Desktop/tdata/user_data/media_cache",
            "Library/Application Support/iMe Desktop/tdata/user_data/cache",
            "Library/Application Support/iMe Desktop/tdata/dumps",
            // Temp folders: nobody has checked what they hold, and it may be an edited document
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/temp",
            "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/2.0b4/acc1/Temp",
            "Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/Temp",
            "Library/Containers/com.tencent.MacWXWork/Data/Library/Application Support/WXWork/Data/corp1/Temp",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq_global/nt_temp",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/Temp",
            "Library/Application Support/DingTalkMac/temp",
            // A browser data folder: it can hold logins, and another pass lists its caches
            "Library/Application Support/DingTalkMac/web_cache",
            "Library/Application Support/LarkShell/web_cache",
            "Library/Application Support/Feishu/web_cache",
            // Folders other passes already read
            "Library/Containers/com.tencent.xinWeChat/Data/Library/Caches",
            "Library/Containers/com.tencent.WeWorkMac/Data/Library/Caches",
            "Library/Containers/com.tencent.qq/Data/Library/Caches",
            "Library/Containers/com.dingtalk.mac/Data/Library/Caches/Cache",
            "Library/Caches/DingTalk/Cache",
            // Databases, sidecars, cookies, credentials, skipped account folders
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/db_storage/message.db",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/cache/msg_0.db",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_abc/cache/msg_0.db-journal",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/backup/cache",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/all_users/cache",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/login/cache",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_db",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Cache/chat.sqlite",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Cache/chat.sqlite-journal",
            "Library/Application Support/LarkShell/sdk_storage/uid1/cache/local.db-wal",
            "Library/Application Support/LarkShell/sdk_storage/uid1/cache/local.sqlite3-wal",
            "Library/Application Support/LarkShell/sdk_storage/uid1/cache/local.sqlite3-shm",
            "Library/Application Support/LarkShell/sdk_storage/uid1/cache/local.sqlite3-journal",
            "Library/Application Support/Telegram Desktop/tdata/key_datas",
            "Library/Application Support/discord/Local Storage",
            "Library/Application Support/Slack/Cookies"
        ]

        for relative in forbidden {
            let full = "\(home)/\(relative)"
            #expect(ChatAppScanPolicy.match(full, home: home) == nil, "Must refuse \(relative)")
        }
    }

    /// WeChat, WeCom and QQ drop old media from their servers, so a preview may not
    /// come back. Clean Safe Items and scheduled cleans must never take one.
    @Test("Every row's text has the row's level, and previews are never Safe")
    func rowLevelsMatchTheirText() {
        for row in ChatCacheRow.allCases {
            #expect(ExplanationDatabase.record(forKey: row.rawValue)?.safetyLevel == row.safetyLevel, "\(row)")
            #expect(ExplanationDatabase.definitionKey(forFolderName: row.rawValue) == row.rawValue, "\(row)")
        }
        let checkFirst = ChatCacheRow.allCases.filter { $0.safetyLevel != .safe }
        #expect(checkFirst == [.wechatCache, .wecomThumbnails, .qqThumbnails, .telegramCache])
    }

    /// One row can hold the folders of several accounts, and the scanner names each
    /// location by the row's key, which means nothing to a user.
    @MainActor
    @Test("The confirm sheet names a chat folder by its account and place, never by the row's key")
    func confirmSheetLabels() {
        let library = "\(DeletionSafetyPolicy.cachedHomePath)/Library"
        let cases: [(relative: String, row: ChatCacheRow, label: String)] = [
            ("Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_1/cache", .wechatCache, "wxid_1/cache"),
            ("Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_2/cache", .wechatCache, "wxid_2/cache"),
            ("Containers/com.tencent.qq/Data/Library/Application Support/QQ/10001/nt_qq/nt_data/Thumb", .qqThumbnails, "10001/nt_qq/nt_data/Thumb"),
            ("Application Support/Telegram Desktop/tdata/user_data/cache", .telegramCache, "user_data/cache"),
            ("Application Support/Slack/logs", .slackLogs, "logs")
        ]
        for entry in cases {
            let location = CacheLocation(
                path: URL(fileURLWithPath: "\(library)/\(entry.relative)"),
                sizeBytes: 1, lastModified: .distantPast, folderName: entry.row.rawValue
            )
            #expect(PurgeStore.DeletionCandidate.cacheLocationLabel(location) == entry.label)
        }
    }

    /// A name `match` turns down must still be refused by the check itself. It once
    /// answered "not mine", which left the entry to whatever broader rule covered
    /// the folder, and skipped the running app check too.
    @Test("Refuses a protected entry directly inside a target, whether or not the app runs",
          arguments: [
              "state.db", "state.db-wal", "Cookies", "Cookies-journal", "Local Storage", "login", "Login Data",
              "Login Data-journal", "Web Data", "History", "Preferences", "Local State", "WebStorage", "temp", "RWTemp"
          ])
    func refusesProtectedEntryInsideTarget(name: String) throws {
        let fm = FileManager.default
        let (base, tempHome) = try makeTempHome()
        defer { try? fm.removeItem(at: base) }

        for relative in [
            "Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat/Caches",
            "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/12345/nt_qq/nt_data/Cache",
            "Library/Application Support/DingTalkMac/Logs"
        ] {
            let target = tempHome.appendingPathComponent(relative, isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let entry = target.appendingPathComponent(name)
            let ordinary = target.appendingPathComponent("f_0001")
            let folder = target.appendingPathComponent("folder", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
            try Data("x".utf8).write(to: entry)
            try Data("x".utf8).write(to: ordinary)

            let check = FileDeleter.defaultImmediateMoveCheck(home: tempHome.path, chatRunningBundleIDs: { [] })
            #expect(!check(entry), "\(relative)/\(name)")
            #expect(check(ordinary), "\(relative)")
            #expect(!check(folder), "\(relative)/folder/\(name)")
            for running in [Set<String>(), ["com.tencent.qq", "com.tencent.xinwechat", "com.alibaba.dingtalkmac"]] {
                for inspectSubtree in [true, false] {
                    #expect(ChatAppScanPolicy.refusesDeletion(
                        entry, home: tempHome.path, runningBundleIDs: running, inspectSubtree: inspectSubtree
                    ), "\(relative)/\(name)")
                }
            }
        }
    }

    /// Rows are merged by exact path, so a chat row above or below another pass's
    /// row would count the same bytes twice.
    @Test("No chat row contains, or sits in, a folder the cache passes already read")
    func chatRowsNeverOverlapOtherRows() throws {
        let fm = FileManager.default
        let (base, tempHome) = try makeTempHome()
        defer { try? fm.removeItem(at: base) }

        for relative in [
            "Library/Containers/com.tencent.xinWeChat/Data/Library/Caches/GPUCache",
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_1/cache",
            "Library/Containers/com.tencent.WeWorkMac/Data/Library/Caches/GPUCache",
            "Library/Containers/com.tencent.qq/Data/Library/Caches/GPUCache",
            "Library/Containers/com.dingtalk.mac/Data/Library/Caches/Cache",
            "Library/Caches/DingTalk/Cache",
            "Library/Caches/DingTalk/Logs"
        ] {
            try fm.createDirectory(at: tempHome.appendingPathComponent(relative), withIntermediateDirectories: true)
        }

        let chat = ChatAppScanPolicy.discoverTargets(home: tempHome, access: .full, runningBundleIDs: [])
            .map { $0.url.standardizedFileURL.path }
        #expect(chat.count == 1)
        let others = CacheDiscoveryPaths.containerCacheURLs(home: tempHome).map(\.standardizedFileURL.path)
            + [tempHome.appendingPathComponent("Library/Caches/DingTalk").standardizedFileURL.path]
        #expect(others.count == 5)
        for row in chat {
            for other in others {
                #expect(!PathContainment.isSameOrInside(row, other) && !PathContainment.isSameOrInside(other, row), "\(row) and \(other)")
            }
        }
    }

    @Test("Uses verified bundle IDs for Telegram Desktop and Lark, including case-insensitive matching")
    func usesVerifiedBundleIDsForRunningChecks() {
        let telegramDesktop = URL(fileURLWithPath: "\(home)/Library/Application Support/Telegram Desktop/tdata/user_data/cache")
        let larkLogs = URL(fileURLWithPath: "\(home)/Library/Application Support/LarkShell/logs")
        let wechatCache = URL(fileURLWithPath: "\(home)/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_1/cache")

        // Review #1: Telegram Desktop uses com.tdesktop.Telegram; Lark uses com.larksuite.larkApp
        #expect(ChatAppScanPolicy.refusesDeletion(telegramDesktop, home: home, runningBundleIDs: ["com.tdesktop.telegram"], inspectSubtree: false))
        #expect(!ChatAppScanPolicy.refusesDeletion(telegramDesktop, home: home, runningBundleIDs: ["ru.keepcoder.telegram"], inspectSubtree: false))
        #expect(ChatAppScanPolicy.refusesDeletion(larkLogs, home: home, runningBundleIDs: ["com.larksuite.larkapp"], inspectSubtree: false))
        #expect(ChatAppScanPolicy.refusesDeletion(larkLogs, home: home, runningBundleIDs: ["com.bytedance.feishu"], inspectSubtree: false))
        #expect(!ChatAppScanPolicy.refusesDeletion(larkLogs, home: home, runningBundleIDs: [], inspectSubtree: false))
        #expect(ChatAppScanPolicy.refusesDeletion(wechatCache, home: home, runningBundleIDs: ["com.tencent.xinwechat"], inspectSubtree: false))
        #expect(!ChatAppScanPolicy.refusesDeletion(wechatCache, home: home, runningBundleIDs: ["com.tencent.qq"], inspectSubtree: false))
    }

    @Test("Leaves Purge's existing native Telegram media cache row untouched when Telegram is open")
    func leavesNativeTelegramMediaRowUntouched() {
        let nativeMedia = URL(fileURLWithPath: "\(home)/\(CacheDiscoveryPaths.telegramGroupContainerRelative)/account-1/postbox/media")

        #expect(ChatAppScanPolicy.owningChatApp(for: nativeMedia.path, home: home) == nil)
        #expect(!ChatAppScanPolicy.refusesDeletion(nativeMedia, home: home, runningBundleIDs: ["ru.keepcoder.telegram"], inspectSubtree: false))
        #expect(!ChatAppScanPolicy.refusesDeletion(nativeMedia, home: home, runningBundleIDs: ["com.tdesktop.telegram"], inspectSubtree: false))
    }

    @Test("Inspects subdirectories before moving and refuses nested cookies, DB sidecars, or symlinks")
    func inspectsSubtreeForProtectedEntries() throws {
        let fm = FileManager.default
        let (base, tempHome) = try makeTempHome()
        defer { try? fm.removeItem(at: base) }

        let target = tempHome.appendingPathComponent("Library/Application Support/LarkShell/logs", isDirectory: true)
        let cleanDir = target.appendingPathComponent("clean", isDirectory: true)
        let cookieDir = target.appendingPathComponent("nested-cookies", isDirectory: true)
        let walDir = target.appendingPathComponent("nested-wal", isDirectory: true)
        let linkDir = target.appendingPathComponent("nested-link", isDirectory: true)
        let external = base.appendingPathComponent("outside", isDirectory: true)

        try fm.createDirectory(at: cleanDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cookieDir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: walDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: linkDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)

        try Data("ok".utf8).write(to: cleanDir.appendingPathComponent("app.log"))
        try Data("secret".utf8).write(to: cookieDir.appendingPathComponent("sub/Cookies"))
        try Data("wal".utf8).write(to: walDir.appendingPathComponent("local.sqlite3-wal"))
        try fm.createSymbolicLink(at: linkDir.appendingPathComponent("escape"), withDestinationURL: external)

        #expect(!ChatAppScanPolicy.refusesDeletion(cleanDir, home: tempHome.path, runningBundleIDs: [], inspectSubtree: true))
        #expect(ChatAppScanPolicy.refusesDeletion(cookieDir, home: tempHome.path, runningBundleIDs: [], inspectSubtree: true))
        #expect(ChatAppScanPolicy.refusesDeletion(walDir, home: tempHome.path, runningBundleIDs: [], inspectSubtree: true))
        #expect(ChatAppScanPolicy.refusesDeletion(linkDir, home: tempHome.path, runningBundleIDs: [], inspectSubtree: true))
    }

    /// The folder is listed once, then emptied entry by entry. The chat app opens after
    /// the first entry moves, so the rest stay, each as a skipped row, and so does the
    /// folder. The folder and its entries don't exist, and the fake Trash moves nothing.
    @Test("A clean stops moving entries once the check refuses, and the folder stays")
    func cleanStopsMidwayWhenTheCheckRefuses() async throws {
        let library = URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath).appendingPathComponent("Library", isDirectory: true)
        let target = library.appendingPathComponent("Application Support/LarkShell/sdk_storage/purge-test-\(UUID().uuidString)/cache", isDirectory: true)
        // Entries the general allowlist offers without reading them, so the only thing
        // that can stop one is the check the loop makes for a chat folder.
        let entries = (1...3).map { library.appendingPathComponent("Caches/com.purge.test.chat-\($0)-\(UUID().uuidString)") }
        try #require(DeletionSafetyPolicy.shouldDeleteContentsOnly(target))
        let trash = FakeTrash()
        let deleter = FileDeleter(
            trash: trash.trash,
            listContents: { _ in entries },
            immediateMoveCheck: { _ in trash.trashedPaths.isEmpty }
        )

        let report = try await deleter.deleteItems(at: [target])

        #expect(trash.trashedPaths == [entries[0].standardizedFileURL.path])
        #expect(report.skippedItems.map(\.path) == entries.dropFirst().map(\.path))
        #expect(report.deletedItems.map(\.path) == [target.path])
        #expect(report.failedItems.isEmpty)
    }

    @Test("Refuses an entry once its folder, or one above it, has become a link", arguments: ["logs", "Slack"])
    func moveCheckRefusesAnEntryReachedThroughALink(linked: String) throws {
        let fm = FileManager.default
        let (base, tempHome) = try makeTempHome()
        defer { try? fm.removeItem(at: base) }

        let app = tempHome.appendingPathComponent("Library/Application Support/Slack", isDirectory: true)
        let entry = app.appendingPathComponent("logs/old.log")
        try fm.createDirectory(at: entry.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("log".utf8).write(to: entry)
        let check = FileDeleter.defaultImmediateMoveCheck(home: tempHome.path, chatRunningBundleIDs: { [] })
        #expect(check(entry))

        // The same path now names a file somewhere else.
        let folder = linked == "Slack" ? app : app.appendingPathComponent("logs", isDirectory: true)
        let elsewhere = base.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.moveItem(at: folder, to: elsewhere)
        try fm.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
        #expect(fm.fileExists(atPath: entry.path))
        #expect(!check(entry))
    }

    @Test("The move check follows the running app and refuses nested protected content")
    func moveCheckFollowsRunningAppAndNestedContent() throws {
        let fm = FileManager.default
        let (base, tempHome) = try makeTempHome()
        defer { try? fm.removeItem(at: base) }

        let target = tempHome.appendingPathComponent("Library/Application Support/Slack/logs", isDirectory: true)
        let cleanFile = target.appendingPathComponent("old.log")
        let dirtyDir = target.appendingPathComponent("profile-dir", isDirectory: true)
        try fm.createDirectory(at: dirtyDir, withIntermediateDirectories: true)
        try Data("log".utf8).write(to: cleanFile)
        try Data("db".utf8).write(to: dirtyDir.appendingPathComponent("state.db-journal"))

        let running = LockedBox(Set<String>())
        let check = FileDeleter.defaultImmediateMoveCheck(
            home: tempHome.path,
            chatRunningBundleIDs: { running.get() }
        )

        #expect(check(cleanFile))
        #expect(!check(dirtyDir))

        // Simulate owning app launching mid-batch
        running.set(["com.tinyspeck.slackmacgap"])
        #expect(!check(cleanFile))
    }

    @Test("Discovery skips symlinks and running apps and separates limited vs full access")
    func discoveryRespectsSymlinksAccessAndRunningState() throws {
        let fm = FileManager.default
        let (base, tempHome) = try makeTempHome()
        defer { try? fm.removeItem(at: base) }

        let dingLogs = tempHome.appendingPathComponent("Library/Application Support/DingTalkMac/Logs", isDirectory: true)
        let wechatCache = tempHome.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/acc1/cache", isDirectory: true)
        let telegramCache = tempHome.appendingPathComponent("Library/Application Support/Telegram Desktop/tdata/user_data/cache", isDirectory: true)
        let external = base.appendingPathComponent("external", isDirectory: true)
        let discordRoot = tempHome.appendingPathComponent("Library/Application Support/discord", isDirectory: true)
        try fm.createDirectory(at: dingLogs, withIntermediateDirectories: true)
        try fm.createDirectory(at: wechatCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: telegramCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        try fm.createDirectory(at: discordRoot, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: discordRoot.appendingPathComponent("logs"), withDestinationURL: external)

        let limited = ChatAppScanPolicy.discoverTargets(home: tempHome, access: .limited, runningBundleIDs: [])
        #expect(limited.contains { $0.url.standardizedFileURL.path == dingLogs.standardizedFileURL.path })
        #expect(limited.contains { $0.url.standardizedFileURL.path == telegramCache.standardizedFileURL.path })
        #expect(!limited.contains { $0.app == .wechat })
        #expect(!limited.contains { $0.app == .discord })

        let full = ChatAppScanPolicy.discoverTargets(home: tempHome, access: .full, runningBundleIDs: [])
        #expect(full.contains { $0.url.standardizedFileURL.path == wechatCache.standardizedFileURL.path })
        #expect(!full.contains { $0.app == .discord })

        let desktopRunning = ChatAppScanPolicy.discoverTargets(home: tempHome, access: .full, runningBundleIDs: ["com.tdesktop.telegram"])
        #expect(!desktopRunning.contains { $0.app == .telegram })

        let wechatRunning = ChatAppScanPolicy.discoverTargets(home: tempHome, access: .full, runningBundleIDs: ["com.tencent.xinwechat"])
        #expect(!wechatRunning.contains { $0.app == .wechat })

        #expect(DeletionSafetyPolicy.shapeLinkRefusesDeletion(
            standardizedPath: discordRoot.appendingPathComponent("logs").standardizedFileURL.path,
            home: tempHome.path
        ))
    }

    @Test("SafetyTierList rates chat logs and plain caches Safe, and folders with pictures Check First")
    func chatCacheTiers() {
        let safePaths = [
            "\(DeletionSafetyPolicy.cachedHomePath)/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/acc1/log",
            "\(DeletionSafetyPolicy.cachedHomePath)/Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/123/nt_qq/nt_data/Cache",
            "\(DeletionSafetyPolicy.cachedHomePath)/Library/Application Support/LarkShell/sdk_storage/u1/log"
        ]
        for path in safePaths {
            let level = SafetyTierList.evaluate(folderName: "Cache", path: URL(fileURLWithPath: path))
            #expect(level == .safe, "Expected .safe for \(path), got \(String(describing: level))")
        }
        for relative in [
            "Application Support/Telegram Desktop/tdata/user_data/cache",
            "Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/acc1/cache",
            "Group Containers/5A4RE8SF68.com.tencent.xinWeChat/Caches",
            "Containers/com.tencent.qq/Data/Library/Application Support/QQ/123/nt_qq/nt_data/Thumb",
            "Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/p1/Caches/Thumb"
        ] {
            let url = URL(fileURLWithPath: "\(DeletionSafetyPolicy.cachedHomePath)/Library/\(relative)")
            #expect(SafetyTierList.evaluate(folderName: "Cache", path: url) == .medium, "\(relative)")
        }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}
