import Foundation

/// The single source of truth for the identifiers and code-signing requirements the
/// app and the privileged helper use to find and vouch for each other. Both targets
/// compile this file, so the two ends can never drift apart on a name or a
/// requirement string — a drift that would surface only as a silent XPC failure.
enum PurgeHelperConstants {
    /// launchd label, Mach service name, and helper bundle identifier — all one string.
    static let machServiceName = "io.getpurge.helper"

    /// The helper's build version, shared so the app and the daemon agree on it.
    /// Bump it whenever the helper's behaviour changes: the app compares this against
    /// the version a running helper reports and re-registers when an older copy
    /// survived an update.
    ///
    /// v3 adds the administrator-only caller gate and the ownership-reporting move, so
    /// an app that talks the v3 protocol re-registers any surviving v2 helper first.
    /// v4 opens the Trash search-only, so privacy protection no longer blocks it, and
    /// quits when idle, so an update never leaves an old copy running.
    /// v5 accepts app bundles at any depth inside an Applications folder, never
    /// through a package, symlink, or hidden folder (#143).
    /// v6 also accepts the entries a finished macOS update left in `macOS Install
    /// Data`, and only while they are older than the installed system (#127).
    /// v7 says why a move did not happen: a refusal for the whole request, and an
    /// errno for each path that stayed (#299).
    /// v8 moves for a standard account once an administrator types their name and
    /// password into the macOS dialog the helper asks for, checks every path again
    /// after the dialog, and never moves or hands back a file with a second name
    /// (#314).
    /// v9 also accepts leftovers in Application Scripts, Cookies and WebKit in the
    /// user's Library, and in `/Library/Caches`, `/Library/Preferences` and
    /// `/Library/Logs`, where it takes only a name shaped like a bundle
    /// identifier and refuses Apple's own and hidden entries (#352).
    /// v10 refuses the sound libraries Logic Pro and GarageBand share in
    /// `/Library`, and everything inside them (#476).
    /// v11 also accepts helper tools in `/Library/PrivilegedHelperTools`, under
    /// the same rule as the shared folders: a name shaped like a bundle
    /// identifier, never Apple's and never hidden (#462).
    static let version = "11"

    /// The authorization right the helper asks for before it moves anything for a
    /// standard account (#314). An administrator approves it in the macOS dialog.
    static let removalRightName = "io.getpurge.helper.remove-admin-locked-app"

    /// What `removalRightName` requires: an administrator's name and password, typed
    /// for this request alone. `shared` false keeps a password typed elsewhere in the
    /// session from counting, and a `timeout` of 0 makes every request ask again.
    ///
    /// Any process may add a right macOS doesn't know yet, so another process could
    /// define this name first with a rule that asks for nothing. The helper therefore
    /// writes this definition as root before every check, and changing a right that
    /// exists takes an administrator or root.
    ///
    /// The prompt is not in the app's string catalog: the helper has no bundle, and
    /// the authorization database takes its translations as a dictionary.
    nonisolated static var removalRightDefinition: [String: Any] {
        [
            "class": "user",
            "group": "admin",
            "authenticate-user": true,
            "shared": false,
            "timeout": 0,
            "allow-root": false,
            "session-owner": false,
            "tries": 10_000,
            "comment": "Lets Purge move apps an administrator installed, and their files, to the Trash of a standard account.",
            // A request can hold several apps, their leftovers in system folders, or
            // a finished macOS update's files, so the prompt names no single app.
            "default-prompt": [
                "": "Purge wants to move apps or files an administrator installed to the Trash.",
                "ru": "Purge хочет переместить в Корзину приложения или файлы, установленные администратором.",
                "zh-Hans": "Purge 想要将管理员安装的应用或文件移到废纸篓。",
                "zh_CN": "Purge 想要将管理员安装的应用或文件移到废纸篓。",
                "tr": "Purge, bir yönetici tarafından yüklenen uygulamaları veya dosyaları Çöp Sepeti'ne taşımak istiyor.",
                "ar": "يريد Purge نقل تطبيقات أو ملفات ثبّتها المسؤول إلى سلة المهملات.",
                "pt-BR": "O Purge quer mover para o Lixo apps ou arquivos que um administrador instalou.",
                "pt_BR": "O Purge quer mover para o Lixo apps ou arquivos que um administrador instalou.",
                "ja": "Purgeが、管理者がインストールしたアプリまたはファイルをゴミ箱に入れようとしています。"
            ]
        ]
    }

    /// The failure code for a path outside the places the helper may move from. Every
    /// other code in a reply's `failureCodes` is an errno, which is never negative.
    static let outsideAllowedLocationsCode = -1

    /// The daemon property list bundled at `Contents/Library/LaunchDaemons/`, named
    /// to `SMAppService.daemon(plistName:)`.
    static let daemonPlistName = "io.getpurge.helper.plist"

    /// The team the app and helper are both signed by. Baked into the requirements
    /// below so a differently-signed binary can neither impersonate the app to the
    /// helper nor the helper to the app.
    static let teamIdentifier = "BX83ZBV95B"

    /// What the helper demands of whoever connects: the genuine, Apple-notarized,
    /// same-team Purge app. Applied with `NSXPCConnection.setCodeSigningRequirement`.
    static let clientRequirement =
        "identifier \"io.getpurge.app\" and anchor apple generic and " +
        "certificate leaf[subject.OU] = \"\(teamIdentifier)\""

    /// What the app demands of the helper it dials, so a planted binary answering on
    /// the same Mach service cannot pose as the helper.
    static let helperRequirement =
        "identifier \"\(machServiceName)\" and anchor apple generic and " +
        "certificate leaf[subject.OU] = \"\(teamIdentifier)\""

    /// Directories whose immediate children the uninstaller may offer as leftovers.
    /// Keep this in the shared file so the root helper enforces the same boundary as
    /// the scanner instead of trusting paths supplied over XPC.
    private static let userLeftoverRelativeRoots = [
        "Library/Application Support",
        "Library/Caches",
        "Library/HTTPStorages",
        "Library/Preferences",
        "Library/Containers",
        "Library/Group Containers",
        "Library/Saved Application State",
        "Library/Logs",
        "Library/LaunchAgents",
        "Library/Application Scripts",
        "Library/Cookies",
        "Library/WebKit"
    ]

    private static let systemLeftoverRoots = [
        "/Library/LaunchDaemons",
        "/Library/Application Support",
        "/Library/LaunchAgents"
    ]

    /// `/Library` folders where macOS keeps its own files beside other apps'
    /// (#352): network settings sit in `/Library/Preferences`, crash reports in
    /// `/Library/Logs`. An entry there is a leftover only when
    /// `isAllowedSharedSystemLeftover` accepts its name.
    /// `/Library/PrivilegedHelperTools` (#462) holds only other apps' tools,
    /// but they run as root, so it takes the same strict rule.
    nonisolated static let sharedSystemLeftoverRoots = [
        "/Library/Caches",
        "/Library/Preferences",
        "/Library/Logs",
        "/Library/PrivilegedHelperTools"
    ]

    /// The sound libraries Logic Pro and GarageBand download into `/Library`
    /// (#476). Never an uninstall leftover: GarageBand's folder matches the app
    /// by name, Logic Pro plays the instruments in it, and Logic keeps a record
    /// of the installed packs that a move from outside would leave wrong. Here
    /// so the root helper refuses them as the app's gate does.
    nonisolated static let soundLibraryPaths = [
        "/Library/Audio/Apple Loops/Apple",
        "/Library/Application Support/Logic",
        "/Library/Application Support/GarageBand"
    ]

    /// Whether `path` is one of `soundLibraryPaths` or anything inside one.
    /// Compared without case, as the startup disk compares names.
    nonisolated static func isSoundLibraryPath(_ path: String) -> Bool {
        let lowered = path.lowercased()
        return soundLibraryPaths.contains { folder in
            let folder = folder.lowercased()
            return lowered == folder || lowered.hasPrefix(folder + "/")
        }
    }

    /// Identifier prefixes macOS itself uses in the shared system folders,
    /// lowercased: Apple's own, and the printing system's
    /// (`/Library/Preferences/org.cups.printers.plist`).
    private nonisolated static let systemOwnedIdentifierPrefixes = ["com.apple", "org.cups"]

    /// Whether an entry named `name`, directly inside the shared system folder
    /// at `rootPath`, can be an app's leftover. The name must be shaped like a
    /// bundle identifier, with at least two parts around a dot and no space,
    /// which keeps out what macOS names in plain words (`DiagnosticReports`,
    /// `CrashReporter`, `Bluetooth`, `SystemConfiguration`, `Desktop Pictures`,
    /// `systemmigrationd.plist`). Never a hidden entry
    /// (`.GlobalPreferences.plist`), never one of Apple's or the printing
    /// system's, and never a bare log file (`MCXTools.log`). In
    /// `/Library/Preferences` only a `.plist`, and the identifier is the name
    /// without it. The app's gate and the helper both ask here, so neither can
    /// accept an entry the other refuses.
    nonisolated static func isAllowedSharedSystemLeftover(name: String, inRootAt rootPath: String) -> Bool {
        let lower = name.lowercased()
        guard !lower.hasPrefix("."), !lower.contains(" ") else { return false }
        var identifier = lower
        if rootPath == "/Library/Preferences" {
            guard lower.hasSuffix(".plist") else { return false }
            identifier = String(lower.dropLast(".plist".count))
        } else if lower.hasSuffix(".log") {
            return false
        }
        for prefix in systemOwnedIdentifierPrefixes where identifier == prefix || identifier.hasPrefix(prefix + ".") {
            return false
        }
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && !parts.contains { $0.isEmpty }
    }

    /// Whether the entry at `url`, directly inside the shared system folder at
    /// `rootPath`, can be an app's leftover: its name passes
    /// `isAllowedSharedSystemLeftover`, and in `/Library/Preferences` it is a
    /// settings file, not a folder or a link named like one. In
    /// `/Library/PrivilegedHelperTools` it is a helper tool, which is one
    /// file, never a folder (#462).
    nonisolated static func isAllowedSharedSystemLeftoverEntry(_ url: URL, inRootAt rootPath: String) -> Bool {
        guard isAllowedSharedSystemLeftover(name: url.lastPathComponent, inRootAt: rootPath) else { return false }
        return !regularFileOnlyRoots.contains(rootPath) || isRegularFileOrMissing(url)
    }

    /// The shared folders whose entries must be regular files.
    nonisolated static let regularFileOnlyRoots: Set<String> = [
        "/Library/Preferences",
        "/Library/PrivilegedHelperTools"
    ]

    /// True for a regular file, read without following a link. Also true when
    /// nothing is there, since there is then nothing to move. A folder, a link
    /// or any other kind of entry is false.
    nonisolated static func isRegularFileOrMissing(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return errno == ENOENT }
        return (info.st_mode & S_IFMT) == S_IFREG
    }

    /// A real application bundle, as opposed to a folder whose name ends in
    /// `.app` because its bundle id does (`com.granola.app`). The app's gate
    /// refuses one under a leftover root, so the helper does too.
    nonisolated static func isRealAppBundle(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "app"
            && FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Info.plist").path)
    }

    /// Every leftover directory, the user's under `homeDirectory` first. A copy of
    /// `AppUninstallScanPolicy.leftoverSearchRoots`, which the helper does not
    /// compile; a test checks the two match (#189).
    static func leftoverRoots(homeDirectory: URL) -> [URL] {
        let home = homeDirectory.standardizedFileURL
        let userRoots = userLeftoverRelativeRoots.map {
            home.appendingPathComponent($0, isDirectory: true).standardizedFileURL
        }
        let machineRoots = systemLeftoverRoots.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
        }
        let sharedRoots = sharedSystemLeftoverRoots.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
        }
        return userRoots + machineRoots + sharedRoots
    }

    /// Returns true only for locations the app-uninstall scanner can produce:
    /// an app bundle in an Applications folder (at any depth, never through
    /// another bundle or package), or one direct child of a known leftover
    /// directory, never a real application bundle. In a folder macOS shares
    /// with other apps the child must also pass
    /// `isAllowedSharedSystemLeftoverEntry`. Symlinks are rejected so an
    /// allowed-looking path cannot redirect the root helper somewhere else
    /// between path components.
    static func isAllowedUninstallLocation(_ url: URL, homeDirectory: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        guard standardized.path == resolved.path else { return false }
        if isSoundLibraryPath(standardized.path) { return false }

        let home = homeDirectory.standardizedFileURL
        let parent = standardized.deletingLastPathComponent().path
        if sharedSystemLeftoverRoots.contains(parent) {
            return isAllowedSharedSystemLeftoverEntry(standardized, inRootAt: parent)
                && !isRealAppBundle(standardized)
        }
        if leftoverRoots(homeDirectory: homeDirectory).contains(where: { $0.path == parent }) {
            return !isRealAppBundle(standardized)
        }

        let appRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)
        ]
        guard standardized.pathExtension.lowercased() == "app" else { return false }
        // The same reach the uninstaller's picker walks; the helper target
        // compiles `AppBundleReach` too.
        return AppBundleReach.folderDepth(
            ofAppAtPath: standardized.path,
            roots: appRoots.map { $0.standardizedFileURL.path }
        ) != nil
    }

    /// One entry directly inside `macOS Install Data`, never `Locked Files`, and
    /// never reached through a symlink. Where the path is, not whether the folder
    /// is a leftover: that date rule is `installLeftoverRuleHolds` below.
    static func isAllowedInstallLeftoverLocation(
        _ url: URL,
        root: URL = MacOSInstallLeftovers.root
    ) -> Bool {
        let standardized = url.standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        guard standardized.path == resolved.path else { return false }
        return MacOSInstallLeftovers.isEntryPath(standardized.path, root: root)
    }

    /// Everything the helper will move: an uninstall location, or a macOS install
    /// leftover while `installLeftoverRuleHolds`. The helper works that rule out
    /// itself, once per request and before it moves anything, because each move
    /// changes the folder's date. It never takes the app's word for it.
    static func isAllowedMoveSource(
        _ url: URL,
        homeDirectory: URL,
        installLeftoverRuleHolds: Bool
    ) -> Bool {
        if isAllowedUninstallLocation(url, homeDirectory: homeDirectory) { return true }
        return installLeftoverRuleHolds && isAllowedInstallLeftoverLocation(url)
    }
}

/// Why the helper refused a whole move request, sent as the raw value. Both targets
/// compile this file, so the numbers can't drift apart (#299).
nonisolated enum HelperMoveRefusal: Int, Sendable {
    /// The helper took the request. Some paths may still have failed.
    case accepted = 0
    /// The connecting account is not an administrator (#182), and no administrator
    /// approved this request: the dialog was cancelled, or the request had none (#314).
    case notAdministrator = 1
    /// The account's `~/.Trash` is missing, a symlink, or not its own.
    case invalidTrash = 2
    /// No connection to read the caller from, or the caller is root or has no home.
    case invalidPeer = 3
    /// The helper could not ask for an administrator's approval: it could not set up
    /// its authorization right, or could not read the app's authorization (#314).
    case approvalUnavailable = 4
}

/// The privileged operations the helper exposes over XPC. Deliberately tiny: the
/// helper runs as root, so every method here is attack surface. It does exactly one
/// thing — move already-chosen paths into a Trash directory and hand ownership back
/// to the user — and nothing that could be turned into an arbitrary-write primitive.
@objc(PurgeHelperProtocol) protocol PurgeHelperProtocol {
    /// Moves each path in `paths` into the connecting user's Trash as root, then hands
    /// ownership back to that same user so they can empty the Trash unaided.
    /// Replies with the subset of `paths` that are now gone from their source.
    ///
    /// Kept for wire compatibility with a v2 app talking to a v3 helper. New callers
    /// use `moveToTrashReportingOwnership`, which also names the items whose ownership
    /// could not be fully handed back.
    func moveToTrash(
        paths: [String],
        withReply reply: @escaping (_ movedPaths: [String]) -> Void
    )

    /// Same move as `moveToTrash`, but the reply also names the subset of moved items
    /// whose ownership could not be fully handed back to the user. Those items really
    /// did move to the Trash, but emptying them may prompt for a password, so the app
    /// can say so honestly instead of reporting a clean success.
    func moveToTrashReportingOwnership(
        paths: [String],
        withReply reply: @escaping (_ movedPaths: [String], _ ownershipIncompletePaths: [String]) -> Void
    )

    /// Same move as `moveToTrashReportingOwnership`, and the reply also says why
    /// anything stayed. `refusal` is a `HelperMoveRefusal` raw value for the whole
    /// request. `failureCodes` maps each path that was tried and stayed to its errno,
    /// or to `PurgeHelperConstants.outsideAllowedLocationsCode` (#299). Only an app
    /// that found a v7 helper calls this.
    func moveToTrashReportingFailures(
        paths: [String],
        withReply reply: @escaping (
            _ movedPaths: [String],
            _ ownershipIncompletePaths: [String],
            _ failureCodes: [String: Int],
            _ refusal: Int
        ) -> Void
    )

    /// Same move and reply as `moveToTrashReportingFailures`. When the connecting
    /// account is not an administrator, the helper first asks for an administrator's
    /// name and password, through `authorization`: the external form of an empty
    /// `AuthorizationRef` the app made, which shows the dialog in the app's session.
    /// An administrator's request never asks (#314). Only an app that found a v8
    /// helper calls this.
    func moveToTrashWithAuthorization(
        paths: [String],
        authorization: Data,
        withReply reply: @escaping (
            _ movedPaths: [String],
            _ ownershipIncompletePaths: [String],
            _ failureCodes: [String: Int],
            _ refusal: Int
        ) -> Void
    )

    /// Round-trips the helper's build version so the app can tell whether an older
    /// helper is still installed after an update and re-register if so.
    func helperVersion(withReply reply: @escaping (_ version: String) -> Void)
}
