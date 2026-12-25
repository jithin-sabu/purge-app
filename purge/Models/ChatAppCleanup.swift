import Foundation

/// Supported messaging apps whose regenerable caches, media, and received files
/// Purge can clean (Refs #604).
nonisolated enum ChatAppKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case wechat
    case wecom
    case qq
    case dingtalk
    case feishu
    case telegram
    case ime
    case discord
    case slack

    var id: Self { self }

    var displayName: String {
        switch self {
        case .wechat: return String(localized: "WeChat")
        case .wecom: return String(localized: "WeCom")
        case .qq: return "QQ"
        case .dingtalk: return String(localized: "DingTalk")
        case .feishu: return String(localized: "Feishu / Lark")
        case .telegram: return "Telegram"
        case .ime: return "iMe"
        case .discord: return "Discord"
        case .slack: return "Slack"
        }
    }

    /// Lowercased bundle identifiers matched against `NSRunningApplication.bundleIdentifier`.
    var bundleIDs: Set<String> {
        switch self {
        case .wechat: return ["com.tencent.xinwechat"]
        case .wecom: return ["com.tencent.weworkmac", "com.tencent.macwxwork"]
        case .qq: return ["com.tencent.qq"]
        case .dingtalk: return ["com.alibaba.dingtalkmac", "com.dingtalk.mac"]
        case .feishu: return ["com.electron.lark", "com.bytedance.feishu", "com.larksuite.lark"]
        case .telegram: return ["ru.keepcoder.telegram"]
        case .ime: return ["com.ime.ime"]
        case .discord: return ["com.hnc.discord"]
        case .slack: return ["com.tinyspeck.slackmacgap"]
        }
    }

    /// Key prefix in `purge/Resources/explanations.json`.
    var explanationKeyPrefix: String {
        rawValue
    }

    func explanationKey(for bucket: ChatCacheBucket) -> String {
        switch bucket {
        case .cache:
            return "\(explanationKeyPrefix)-cache"
        case .media, .files:
            return "\(explanationKeyPrefix)-media"
        }
    }
}

/// Risk classification for chat app directories.
///
/// Only `.cache` holds data the app rebuilds automatically (`.safe`).
/// `.media` and `.files` can hold photos, videos, or attachments that may have
/// expired on the server and cannot be downloaded again, so they are always
/// `.medium` (Check First) and never part of Clean Safe Items or scheduled cleans.
nonisolated enum ChatCacheBucket: String, CaseIterable, Hashable, Sendable {
    case cache
    case media
    case files

    var safetyLevel: SafetyLevel {
        switch self {
        case .cache: return .safe
        case .media, .files: return .medium
        }
    }

    var headlineSuffix: String {
        switch self {
        case .cache: return String(localized: "Cache")
        case .media: return String(localized: "Media")
        case .files: return String(localized: "Files")
        }
    }
}

/// One discovered chat app folder offered in App Caches.
nonisolated struct ChatCacheTarget: Equatable, Hashable, Sendable {
    let app: ChatAppKind
    let bucket: ChatCacheBucket
    let url: URL
    let explanationKey: String
    let headline: String
}
