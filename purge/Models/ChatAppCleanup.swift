import Foundation

/// Supported messaging apps whose regenerable caches and logs Purge can clean (#604).
nonisolated enum ChatAppKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case wechat
    case wecom
    case qq
    case dingtalk
    case feishu
    case telegram
    case discord
    case slack

    var id: Self { self }

    /// Lowercased bundle identifiers matched against `NSRunningApplication.bundleIdentifier`.
    var bundleIDs: Set<String> {
        switch self {
        case .wechat: return ["com.tencent.xinwechat"]
        case .wecom: return ["com.tencent.weworkmac", "com.tencent.macwxwork"]
        case .qq: return ["com.tencent.qq"]
        case .dingtalk: return ["com.alibaba.dingtalkmac", "com.dingtalk.mac"]
        case .feishu: return ["com.electron.lark", "com.bytedance.feishu", "com.larksuite.lark", "com.larksuite.larkapp"]
        case .telegram: return ["com.tdesktop.telegram"]
        case .discord: return ["com.hnc.discord"]
        case .slack: return ["com.tinyspeck.slackmacgap"]
        }
    }
}

/// A chat app row in App Caches. Folders with the same row are shown as one, so a
/// folder that needs a more careful level has a row of its own. The raw value is
/// its key in `purge/Resources/explanations.json`.
nonisolated enum ChatCacheRow: String, CaseIterable, Hashable, Sendable {
    case wechatCache = "wechat-cache"
    case wechatLogs = "wechat-logs"
    case wecomCache = "wecom-cache"
    case wecomThumbnails = "wecom-thumbnails"
    case qqCache = "qq-cache"
    case qqThumbnails = "qq-thumbnails"
    case dingtalkCache = "dingtalk-cache"
    case feishuCache = "feishu-cache"
    case telegramCache = "telegram-cache"
    case discordLogs = "discord-cache"
    case slackLogs = "slack-cache"

    /// The row for a target folder of `app`, by the folder's own name.
    init(app: ChatAppKind, folderName: String) {
        let name = folderName.lowercased()
        switch app {
        case .wechat: self = name == "log" ? .wechatLogs : .wechatCache
        case .wecom: self = name == "thumb" ? .wecomThumbnails : .wecomCache
        case .qq: self = name == "thumb" ? .qqThumbnails : .qqCache
        case .dingtalk: self = .dingtalkCache
        case .feishu: self = .feishuCache
        case .telegram: self = .telegramCache
        case .discord: self = .discordLogs
        case .slack: self = .slackLogs
        }
    }

    /// Check First for a folder that holds pictures from chats. WeChat, WeCom and
    /// QQ drop old media from their servers, so a preview may not come back once it
    /// is removed (#604). Telegram Desktop's is like the media cache of the App
    /// Store version.
    var safetyLevel: SafetyLevel {
        switch self {
        case .wechatCache, .wecomThumbnails, .qqThumbnails, .telegramCache: return .medium
        case .wechatLogs, .wecomCache, .qqCache, .dingtalkCache, .feishuCache, .discordLogs, .slackLogs: return .safe
        }
    }
}

/// One discovered chat app cache or log folder offered in App Caches.
nonisolated struct ChatCacheTarget: Equatable, Hashable, Sendable {
    let app: ChatAppKind
    let url: URL
    let row: ChatCacheRow
}
