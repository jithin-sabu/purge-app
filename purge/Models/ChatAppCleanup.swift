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

    /// Key in `purge/Resources/explanations.json`.
    var explanationKey: String {
        "\(rawValue)-cache"
    }
}

/// One discovered chat app cache or log folder offered in App Caches.
nonisolated struct ChatCacheTarget: Equatable, Hashable, Sendable {
    let app: ChatAppKind
    let url: URL
    let explanationKey: String
}
