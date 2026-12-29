import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Outcome of running a candidate path through the safety policy.
nonisolated enum DeletionSafetyDecision: Equatable {
    /// Safe to remove.
    case allow
    /// On the never-delete list. Skip silently and drop from any selection.
    case blockedNeverDelete
    /// Not on the whitelist. Skip and surface "This file was skipped for safety".
    case blockedNotWhitelisted

    var skipReason: String? {
        switch self {
        case .allow: return nil
        case .blockedNeverDelete: return "Protected location — not eligible for deletion."
        case .blockedNotWhitelisted: return "This file was skipped for safety"
        }
    }

    var isUserVisibleSkip: Bool {
        self == .blockedNotWhitelisted
    }
}

/// Strict allow / deny policy gating every filesystem removal performed by Purge.
/// Both manual and scheduled cleanup must run paths through `evaluate(_:)` before
/// touching the disk. Any path not explicitly allowed is refused.
enum DeletionSafetyPolicy {
    /// System-level paths that require administrator privileges — not offered for cleanup.
    nonisolated static let systemCacheDeletionPrefixes: [String] = [
        "/Library/Caches",
        "/Library/Updates",
        "/private/var/log",
        "/var/log",
        "/private/var/db/DiagnosticPipeline",
        "/Library/Logs/DiagnosticReports"
    ]

    /// Folders under ~/Library/Caches that must never be offered for cleanup.
    ///
    /// CloudKit and FamilyCircle are macOS-protected (the OS refuses to remove
    /// them even with Full Disk Access). The account/identity daemon caches are
    /// deletable, but wiping them makes accountsd/akd/identityservicesd lose
    /// their cached authorization state and re-hit the login keychain for every
    /// service — the notorious storm of "… wants to use the login keychain"
    /// password prompts. Never offer them; the space is negligible anyway.
    ///
    /// This exact-name set is the record of daemons we have actually caught
    /// causing prompts. It is deliberately paired with
    /// `protectedSystemCacheFolderFragments`: an exact list alone has to be
    /// extended once per newly discovered daemon, and every gap between
    /// discoveries is a prompt storm for the user. The fragment rule closes the
    /// class so a name we have not seen yet is refused by default.
    nonisolated static let protectedSystemCacheFolderNames: Set<String> = [
        "CloudKit",
        "FamilyCircle",
        "com.apple.accountsd",
        "com.apple.appleaccountd",
        "com.apple.amsaccountsd",
        "com.apple.akd",
        "com.apple.AuthenticationServicesCore.AuthenticationServicesAgent",
        "com.apple.identityservicesd",
        "com.apple.iCloudHelper",
        "com.apple.icloudwebd",
        // Caught deleting these in the wild; each forces a re-authorization
        // against the Apple ID and a fresh login-keychain prompt.
        "com.apple.itunescloudd",
        "com.apple.iCloudNotificationAgent",
        "PassKit",
        // Container metadata for every sandboxed app. Rebuilt by macOS, but apps
        // can lose track of their containers until it is, for a few kilobytes.
        "com.apple.containermanagerd"
    ]

    /// Case-insensitive fragments that mark a `~/Library/Caches` top-level
    /// folder as identity, authentication, or payment state.
    ///
    /// Matching is substring, not prefix, because the offenders are spread
    /// across naming conventions (`com.apple.amsaccountsd`,
    /// `com.apple.iCloudNotificationAgent`, bare `PassKit`). Fragments are kept
    /// specific enough to avoid ordinary words — `authkit`/`authentication`
    /// rather than a bare `auth`, which would also swallow "Author".
    ///
    /// Over-matching here is the safe direction: the folder is simply not
    /// offered, and these caches are negligible in size.
    nonisolated static let protectedSystemCacheFolderFragments: [String] = [
        "account",
        "icloud",
        "itunescloud",
        "appleid",
        "authkit",
        "authentication",
        "authorization",
        "identityservice",
        "keychain",
        "passkit",
        // Screen Time usage data does not come back once deleted, and it backs
        // parental controls.
        "screentime",
        // Password managers and authenticators. Vault and unlock state is not
        // worth the risk for the few megabytes these caches hold.
        "1password",
        "agilebits",
        "bitwarden",
        "lastpass",
        "dashlane",
        "keepass",
        "authy",
        "yubico",
        // Input methods keep learned words and user dictionaries next to their caches.
        "inputmethod"
    ]

    /// Case-insensitive prefixes of `~/Library/Caches` and container folders that must
    /// never be offered, even though their names look like ordinary app caches.
    ///
    /// System UI: deleting Finder, Dock, Control Center or System Settings caches
    /// while they run can leave Settings panels blank until logout (Mole hit this,
    /// issue #136 there). Endpoint security and MDM agents: touching a sensor's
    /// files can trip its tamper detection, which a company reports as an attack.
    nonisolated static let protectedCacheFolderPrefixes: [String] = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.systempreferences",
        "com.apple.settings",
        "com.apple.systemsettings",
        "com.crowdstrike.",
        "com.sentinelone.",
        "com.sentinel-labs.",
        "com.eset.",
        "com.jamf.",
        "com.jamfsoftware.",
        "com.paloaltonetworks.",
        "com.cisco.anyconnect",
        "com.cisco.secureclient"
    ]

    nonisolated static func hasProtectedCacheFolderPrefix(_ name: String) -> Bool {
        let lower = name.lowercased()
        return protectedCacheFolderPrefixes.contains { lower.hasPrefix($0) }
    }

    /// macOS-managed folders under ~/Library/Logs that the OS refuses to remove even with
    /// Full Disk Access. They surface inside the "Application Logs" scan but must never be offered.
    nonisolated static let protectedLogFolderNames: Set<String> = [
        "DiagnosticReportsForNewHardware"
    ]

    /// Sandboxed app containers whose cache directories are guarded by macOS.
    nonisolated static let protectedContainerBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.Home",
        "com.apple.homed",
        "com.apple.HomeKit"
    ]

    /// Container bundle-ID prefixes covering Apple's account, authentication,
    /// and password stack (Passwords.app, AuthKit, Apple ID, Apple Pay, and
    /// Internet Accounts extensions). Clearing their caches forces the identity
    /// daemons to re-authorize against the login keychain, triggering repeated
    /// keychain password prompts — never offer them.
    nonisolated static let protectedContainerBundleIDPrefixes: [String] = [
        "com.apple.Passwords",
        "com.apple.AuthKit",
        "com.apple.AppleAccount",
        "com.apple.Accounts",
        "com.apple.PassKit",
        "com.apple.Internet-Accounts",
        "com.apple.ScreenTime",
        "com.1password",
        "com.agilebits",
        "com.bitwarden",
        "com.lastpass",
        "com.dashlane",
        "org.keepassxc",
        "com.authy",
        "com.yubico"
    ]

    /// Whether a container bundle ID belongs to the protected set, by exact
    /// match or protected prefix.
    nonisolated static func isProtectedContainerBundleID(_ bundleID: String) -> Bool {
        if protectedContainerBundleIDs.contains(bundleID) { return true }
        if hasProtectedCacheFolderPrefix(bundleID) { return true }
        // Input methods are often sandboxed, with the learned-word store in the container.
        if bundleID.lowercased().contains("inputmethod") { return true }
        return protectedContainerBundleIDPrefixes.contains { bundleID.hasPrefix($0) }
    }

    /// Folder names allowed to be removed when located anywhere inside the user's home.
    ///
    /// AUDIT: `build`, `dist`, `out`, and `target` are generic names that could,
    /// in principle, match a user-authored directory rather than a build
    /// artifact. This match only authorizes deletion; discovery is driven by
    /// `DevScanner`, which only surfaces these when they sit next to a known
    /// project manifest — so a lone user folder named "out" is never scanned.
    /// Kept as-is deliberately; flagged here so the breadth stays visible.
    nonisolated static let whitelistedFolderNames: Set<String> = [
        "node_modules",
        "venv",
        ".venv",
        "target",
        "Pods",
        ".gradle",
        "DerivedData",
        "build",
        "dist",
        "out",
        ".next",
        ".nuxt",
        ".cache",
        "__pycache__",
        ".turbo",
        ".parcel-cache",
        ".dart_tool"
    ]

    /// Sensitive locations whose path or any descendant must never be removed.
    nonisolated static func neverDeletePrefixes(home: String) -> [String] {
        [
            "\(home)/Library/Keychains",
            "\(home)/Library/Preferences",
            "\(home)/Library/Mail",
            "\(home)/System",
            "\(home)/Pictures",
            "\(home)/Music",
            "\(home)/Movies",
            "/Library",
            "/usr",
            "/bin",
            "/sbin",
            "/etc",
            "/var"
        ]
    }

    /// User content roots that themselves are off-limits, while whitelisted caches
    /// nested below them remain reachable through the whitelist.
    nonisolated static func neverDeleteExactPaths(home: String) -> [String] {
        [
            "\(home)/Library",
            "\(home)/Library/Application Support",
            "\(home)/Documents",
            "\(home)/Desktop",
            "\(home)/Downloads",
            // Gradle's own folder: installed JDKs, `gradle.properties` (often
            // signing or repository keys) and `init.d`. Its caches are offered as
            // subfolders. A stray `~/settings.gradle` made home a project whose
            // `.gradle` the project rule offered whole (#190).
            "\(home)/.gradle",
            // The shared cache folder of many command-line tools, which also holds
            // installed runtimes (`codex-runtimes`) and AI models (`huggingface`).
            // `.cache` is an allowed folder name, so without this the folder-name
            // rule allowed all of it. Its caches are offered as subfolders (#323).
            "\(home)/.cache"
        ]
    }

    /// The user's home path, resolved once. `FileManager.homeDirectoryForCurrentUser`
    /// plus `standardizedFileURL` was previously re-run inside every protection check,
    /// several times per item, on every flush — it cannot change while the app runs.
    nonisolated static let cachedHomePath: String =
        FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

    /// Prebuilt for `cachedHomePath`, which is the only value production ever passes.
    /// The uncached form allocated ~20 interpolated strings per call, per item, per flush.
    private nonisolated static let cachedWhitelistedPrefixes: [String] =
        whitelistedAbsolutePrefixes(home: cachedHomePath)

    nonisolated static func whitelistedPrefixes(home: String) -> [String] {
        home == cachedHomePath ? cachedWhitelistedPrefixes : whitelistedAbsolutePrefixes(home: home)
    }

    /// Absolute paths, with everything inside them, that may be offered for
    /// cleaning. Being listed decides only that: the tier comes from the path's
    /// entry in explanations.json, and Clean Safe Items takes Safe rows alone.
    ///
    /// Most entries are caches and logs their owner rebuilds. Those flagged
    /// `AUDIT` hold things that come back only slowly or by hand, and their
    /// explanations keep them at Check First. An entry inside another one adds
    /// nothing, so none is listed (#185).
    nonisolated static func whitelistedAbsolutePrefixes(home: String) -> [String] {
        [
            "\(home)/Library/Caches",
            "\(home)/Library/Developer/Xcode/DerivedData",
            "\(home)/Library/Developer/Xcode/iOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/DocumentationCache",
            // AUDIT: Xcode Archives hold built .xcarchive bundles + dSYMs. Not
            // user data, but not auto-regenerated — treat as Check First, never Safe.
            "\(home)/Library/Developer/Xcode/Archives",
            "\(home)/.npm",
            "\(home)/.cache/node/corepack",
            "\(home)/.yarn/cache",
            "\(home)/.pnpm-store",
            "\(home)/.gradle/caches",
            // The Gradle versions the wrapper downloaded; a build fetches them again.
            // `~/.gradle/jdks` (installed JDKs), `gradle.properties` and `init.d` are
            // the user's own and are not listed.
            "\(home)/.gradle/wrapper/dists",
            // Caches only. The rest of `~/.android` is emulators (`avd`), the adb key
            // every paired phone trusts, and `debug.keystore`, whose replacement breaks
            // Google Sign-In and Maps keys registered against the old one.
            "\(home)/.android/cache",
            "\(home)/.android/build-cache",
            // Spec repos only. `pod repo add` registrations live here too, so the
            // row is Check First; the pod download cache is ~/Library/Caches/CocoaPods.
            "\(home)/.cocoapods/repos",
            // `~/.sbt` is deliberately NOT listed: it holds the user's own sbt settings
            // (`1.0/global.sbt`, `1.0/plugins`) next to the launcher jars.
            "\(home)/.ivy2/cache",
            "\(home)/.cache/act",
            "\(home)/.cargo/registry",
            // Downloaded packages only. `~/.pub-cache/bin` and `global_packages` hold
            // tools installed with `dart pub global activate`, which are not a cache.
            "\(home)/.pub-cache/hosted",
            "\(home)/.pub-cache/git",
            // The Dart analysis server's byte store, rebuilt as it analyses. The
            // rest of `~/.dartServer` is the server's own ids and preferences.
            "\(home)/.dartServer/.analysis-driver",
            // Hex is Elixir/Erlang's package registry; `packages` is a pure download
            // cache, re-fetched by `mix deps.get`. `~/.mix` is deliberately NOT listed:
            // it holds installed Mix archives (tools the user chose to install), not a cache.
            "\(home)/.hex/packages",
            "\(home)/.cache/rebar3",
            "\(home)/.nuget/packages",
            "\(home)/.bun/install/cache",
            "\(home)/.cabal/packages",
            "\(home)/.swiftpm/cache",
            // AUDIT: Stack's package store, and `~/.cache/bazel`, can be tens of GB.
            // Both re-download rather than being lost, but the next build is very
            // slow, so they are Check First. The rest of `~/.stack` is the user's
            // `config.yaml`, the global project, and installed GHC compilers.
            "\(home)/.stack/pantry",
            "\(home)/.stack/snapshots",
            "\(home)/.cache/bazel",
            // `~/.flutter` is NOT listed: it is a small settings file (analytics
            // consent and client ID), not a cache. Flutter's caches live in the SDK.
            // NOTE: `~/Library/Application Support/MobileSync/Backup` (iPhone/iPad
            // backups) is deliberately NOT on the allowlist. Those backups are
            // non-recoverable, so they must never be scanned, sized, or shown.
            "\(home)/Library/Logs",
            "\(home)/.m2/repository",
            // `~/.gem` as a whole is NOT listed: `gem install --user-install` puts
            // installed gems and their commands (CocoaPods, fastlane) under
            // `~/.gem/ruby/<version>`. Only the spec index and the downloaded `.gem`
            // files in `~/.gem/ruby/<version>/cache` are offered; see
            // `isWhitelistedGemDownloadCachePath`.
            "\(home)/.gem/specs",
            "\(home)/.bundle/cache",
            "\(home)/.composer/cache",
            "\(home)/.cargo/git",
            "\(home)/.terraform.d/plugin-cache",
            "\(home)/.vagrant.d/tmp",
            "\(home)/.zsh_sessions",
            "\(home)/.zcompdump",
            "\(home)/.cache/go-build",
            // Go's module cache is not listed: where it is comes from
            // `GOMODCACHE` or `GOPATH`, so `GoModuleCacheScanPolicy` allows it
            // below, only where it found it (#397). Cargo's shared target
            // folder is not listed either, for the same reason:
            // `CargoTargetDirScanPolicy` allows it below.
            // VS Code's and Cursor's `Cache`, `CachedData` and the Electron apps'
            // `Cache` and `Code Cache` are not listed here: a prefix would allow them
            // by name alone. `isWhitelistedApplicationSupportCachePath` allows them
            // by their Chromium shape (#226).
            "\(home)/Library/Application Support/Code/CachedExtensionVSIXs",
            // NOTE: `~/Library/Application Support/JetBrains` is deliberately NOT on
            // the allowlist. It holds installed plugins and all IDE settings (not a
            // cache), so it must never be scanned, sized, or deleted.
            // NOTE: `~/Library/Application Support/Zed/db` is deliberately NOT listed.
            // It is Zed's workspace state database, not a cache.
            // `~/.cache/ms-playwright` is not listed: a project still runs some of
            // its builds. `PlaywrightBuildScanPolicy` allows one build at a time.
            "\(home)/Library/Developer/CoreSimulator/Devices",
            // Adobe stores its heavy caches under Application Support rather than
            // ~/Library/Caches, so the broad Caches sweep never reaches them. These
            // are the default Common media cache locations only (never a project-local
            // or user-chosen scratch dir); Premiere/After Effects rebuild them on
            // next launch. Safe, not Check First.
            "\(home)/Library/Application Support/Adobe/Common/Media Cache Files",
            "\(home)/Library/Application Support/Adobe/Common/Media Cache",
            // AUDIT: Docker's container holds images/volumes. Re-pullable but
            // deleting can be costly — Check First, not Safe. This list only
            // decides that the path may be offered; the tier comes from the
            // `docker` entry in explanations.json (pinned by DockerSafetyTierTests).
            // (App Caches scan already excludes com.docker.* bundle IDs; this
            // entry is used by the Dev Tools path.)
            "\(home)/Library/Containers/com.docker.docker",
            "\(home)/.vagrant.d/boxes",
            // Added in the 2026-10 allowlist audit, cross-checked against Mole and
            // the places people find "System Data" in practice. Each one is a
            // download, render or build cache its owner recreates or downloads again.
            "\(home)/Library/iTunes/iPhone Software Updates",
            "\(home)/Library/iTunes/iPad Software Updates",
            "\(home)/Library/iTunes/iPod Software Updates",
            "\(home)/Movies/CacheClip",
            "\(home)/Library/Developer/CoreSimulator/Caches",
            "\(home)/Library/Developer/XCTestDevices",
            "\(home)/Library/Developer/Xcode/watchOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/tvOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/visionOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/xrOS DeviceSupport",
            // AUDIT: crash and diagnostic reports Xcode copied from connected
            // devices (#478). `iOS Device Logs` is the older Xcode location.
            // Check First by its explanation: a device keeps its reports only
            // for a while, so a copied report may be the only one left.
            "\(home)/Library/Developer/Xcode/DeviceLogs",
            "\(home)/Library/Developer/Xcode/iOS Device Logs",
            "\(home)/Library/pnpm/store",
            "\(home)/.yarn/berry/cache",
            "\(home)/.cache/pre-commit",
            // Check First. The prek store also holds patches for unstaged work,
            // so only the known cache folders are offered.
            "\(home)/.cache/prek/repos",
            "\(home)/.cache/prek/hooks",
            "\(home)/.cache/prek/tools",
            "\(home)/.cache/prek/cache",
            "\(home)/.cache/prisma",
            // Expo's download caches only; `~/.expo/state.json` holds the login.
            "\(home)/.expo/android-apk-cache",
            "\(home)/.expo/ios-simulator-app-cache",
            "\(home)/.expo/native-modules-cache",
            "\(home)/.expo/schema-cache",
            "\(home)/.expo/template-cache",
            "\(home)/.expo/versions-cache",
            "\(home)/.expo/expo-go",
            // Download caches only; installed Python and Ruby versions are elsewhere.
            "\(home)/.pyenv/cache",
            "\(home)/.rbenv/cache",
            "\(home)/.oh-my-zsh/cache",
            "\(home)/.opam/download-cache",
            // Check First, by their explanations: browsers come back only when asked
            // for, and conda environments link into the package folder.
            "\(home)/.cache/puppeteer",
            "\(home)/.conda/pkgs",
            "\(home)/anaconda3/pkgs",
            "\(home)/miniconda3/pkgs",
            "\(home)/miniforge3/pkgs",
            "\(home)/mambaforge/pkgs",
            "\(home)/opt/anaconda3/pkgs",
            "\(home)/opt/miniconda3/pkgs",
            // Check First by its explanation: Hermes runs tasks unattended and keeps
            // their scratch space here. The rest of `~/.hermes` is config, API keys,
            // sessions and memories, and is not listed.
            "\(home)/.hermes/cache",
            // Download caches found by the #323 survey. nvm's Node downloads, which
            // `nvm cache clear` empties too; installed versions are in `~/.nvm/versions`.
            "\(home)/.nvm/.cache",
            // Templates giget fetched for `nuxi init` and `create-*` tools.
            "\(home)/.cache/giget",
            // The emulator files firebase-tools downloads, and downloads again
            // the next time the emulators start.
            "\(home)/.cache/firebase/emulators",
            // uv's package cache, which `uv cache clean` empties too (#345). Check
            // First by its explanation: a tool started with `uvx` runs from an
            // environment in here, and with `link-mode = "symlink"` an environment's
            // packages are links into it. `~/.local/share/uv` holds the tools from
            // `uv tool install` and uv's Python versions, and is not listed. Old
            // patch versions there have their own shape rule (#405,
            // `UvPythonVersionPolicy`).
            "\(home)/.cache/uv",
            // opencode's cache (#399): the provider and plugin packages it installs,
            // the tools it downloads into `bin`, and its model list. opencode gets
            // all of it again by itself. Check First by its explanation: a running
            // session loads its packages from here, and `bin` holds downloaded tools.
            // `~/.local/share/opencode` holds sessions, snapshots and `auth.json`, and
            // `~/.config/opencode` the settings. Neither is listed. Refused when
            // reached through a link; see `allowlistLinkRefusesDeletion`.
            "\(home)/.cache/opencode",
            // Unity's Package Manager cache (#474): the packages and registry data it
            // downloaded. Editors up to 2023.2 keep it here; Unity 6 keeps it in
            // `~/Library/Caches/Unity/upm`, which the entry above already allows.
            // Check First by its explanation: a project whose `Library` folder is gone
            // fetches its packages again, which needs a connection. The rest of
            // `~/Library/Unity` is never listed, except the Asset Store folders that
            // `isWhitelistedUnityAssetStorePath` allows by name.
            "\(home)/Library/Unity/cache",
            // The videos only. The thumbnails next to them are the covers System
            // Settings shows; deleting those blanks the wallpaper picker.
            "\(home)/Library/Application Support/com.apple.wallpaper/aerials/videos",
            "\(home)/Library/Messages/Caches/Previews",
            // Held back while Mail runs; see `mailRunningRefusesDeletion`.
            "\(home)/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
            // macOS installers in /Applications are matched by
            // `isWhitelistedMacOSInstallerPath`, not a prefix. The old prefix here,
            // "/Applications/Install macOS", never matched a real installer, which is
            // named "Install macOS Sequoia.app".
        ]
    }

    /// Whether Purge may offer this path for manual or scheduled cleanup (no admin prompt).
    ///
    /// Memoised by path, because `filterCacheItems` runs over the *entire* accumulated
    /// result set on every scan flush; without a cache the policy was re-evaluated
    /// (items x flushes) times on the main thread, which profiling showed to be
    /// essentially the whole per-flush cost.
    ///
    /// What may be cached is narrower than it looks. `evaluate` now reads the disk, to
    /// check whether a project marker sits above a generically-named folder. That is
    /// safe to memoise: a `mix.exs` or `composer.json` identifies a project for as long
    /// as the project exists, so the answer cannot flip mid-session.
    ///
    /// Refusals are the exception and are deliberately kept *outside* the cache. Whether
    /// a `.terraform` folder holds state changes the moment someone runs `terraform
    /// apply`, so a verdict cached before that would keep offering a folder that has
    /// since become dangerous. It is re-checked on every call, and only for the handful
    /// of folder names that declare a refusal at all.
    nonisolated static func isOfferedForCleanup(_ url: URL) -> Bool {
        let key = url.standardizedFileURL.path

        if projectArtifactRefusesDeletion(url) { return false }
        // A running browser can still be mapped to an older framework folder after
        // a background update. That answer flips when the user quits, so it stays
        // outside the cache, same as project-artifact refusals.
        if staleBrowserFrameworkRefusesDeletion(url) { return false }
        // Spotify keeps offline downloads alongside its cache. That answer changes
        // the moment the user downloads a playlist, so it is never cached either.
        if spotifyOfflineMusicRefusesDeletion(url) { return false }
        // Which CLI version is in use changes on every auto-update.
        if oldCLIVersionRefusesDeletion(url) { return false }
        // Which tool version, emulator image or Figma profile is in use can
        // change at any time, and an unfinished install becomes old.
        if OldToolVersionScanPolicy.refusesDeletion(url) { return false }
        // Which Playwright builds a project uses changes with every install. The
        // Dev Tools filter asks on the main thread for each build on every scan
        // flush, so it may reuse a read from the last few seconds. `FileDeleter`
        // asks off the main thread, so a move always reads the links again.
        if PlaywrightBuildScanPolicy.refusesDeletion(url, reuseRecentRead: Thread.isMainThread) { return false }
        // The Go module cache is moved whole only while it still holds nothing
        // but modules. Same split as Playwright: a move reads the folder again.
        if GoModuleCacheScanPolicy.refusesDeletion(url, reuseRecentRead: Thread.isMainThread) { return false }
        // Cargo's shared target folder moves only while it still holds nothing
        // but Cargo's output and no build is running. Same split.
        if CargoTargetDirScanPolicy.refusesDeletion(url, reuseRecentRead: Thread.isMainThread) { return false }
        // An Xcode build folder a scan offered must still have Xcode's mark
        // (#480): a file saved at its top since then keeps it. Same split.
        if XcodeBuildFolderScanPolicy.refusesDeletion(url, reuseRecentRead: Thread.isMainThread) { return false }
        // An allowlisted folder, or a folder above the row, can become a link after
        // the scan (#420, #422). Same split as Playwright: the on-screen filter may
        // reuse a read from the last few seconds, and a move reads the disk again.
        if allowlistLinkRefusesDeletion(standardizedPath: key, reuseRecentRead: Thread.isMainThread) { return false }
        // The rules that allow a path by its shape compare text too (#424).
        if shapeLinkRefusesDeletion(standardizedPath: key, reuseRecentRead: Thread.isMainThread) { return false }
        if prekToolsRefuseDeletion(url) { return false }
        if mailRunningRefusesDeletion(url) { return false }
        if ChatAppScanPolicy.refusesDeletion(url) { return false }
        // Claude can start Cowork at any time, and then the VM has its disk open (#468).
        if CoworkVMImageScanPolicy.refusesDeletion(url) { return false }
        // A VN project must still look like one (#591). Same split as Playwright,
        // by the default of `reuseRecentRead`.
        if VNProjectScanPolicy.refusesDeletion(url) { return false }
        // A project's Claude Code sessions must still be there (#597). Same split.
        if ClaudeCodeSessionScanPolicy.refusesDeletion(url) { return false }
        // A daemon's log stays while it runs, and a temp file until it is old.
        if gradleLeftoverRefusesDeletion(url) { return false }

        offeredForCleanupLock.lock()
        let cached = offeredForCleanupCache[key]
        let generation = offeredForCleanupGeneration
        offeredForCleanupLock.unlock()
        if let cached { return cached }

        // Evaluated outside the lock: the scanners call this concurrently, and holding
        // the lock across the evaluation would serialise them onto one another.
        let verdict = !requiresAdminPrivileges(for: url) && evaluate(url) == .allow

        offeredForCleanupLock.lock()
        // A scan looks at a few thousand paths, and the cache only needs to outlast
        // one. It used to keep every path it ever saw (#190); now it starts over when
        // full, which costs one re-evaluation of each path still on screen.
        if offeredForCleanupCache.count >= offeredForCleanupCacheLimit {
            offeredForCleanupCache.removeAll(keepingCapacity: true)
        }
        // A verdict reached before the cache was cleared read the old list of
        // added folders (#318), so it is returned but not kept.
        if generation == offeredForCleanupGeneration {
            offeredForCleanupCache[key] = verdict
        }
        offeredForCleanupLock.unlock()
        return verdict
    }

    /// `allowlistLinkRefusesDeletion` asked for prek's store alone: `repos`,
    /// `hooks`, `tools` and `cache` under `~/.cache/prek`.
    nonisolated static func prekStoreLinkRefusesDeletion(_ url: URL, home: String = cachedHomePath) -> Bool {
        let path = url.standardizedFileURL.path
        guard PathContainment.isInside(path, "\(home)/.cache/prek") else { return false }
        return allowlistLinkRefusesDeletion(standardizedPath: path, home: home)
    }

    /// Installed prek hooks can retain absolute paths to managed Rust tools.
    /// Recheck exclusions before the cached verdict so a hook kept after scanning
    /// also keeps its tools at deletion time.
    nonisolated static func prekToolsRefuseDeletion(
        _ url: URL,
        home: String = cachedHomePath,
        isExcluded: (URL) -> Bool = { ExcludedPathsStore.isExcluded($0) }
    ) -> Bool {
        let root = URL(fileURLWithPath: home).appendingPathComponent(".cache/prek", isDirectory: true)
        let tools = root.appendingPathComponent("tools", isDirectory: true).standardizedFileURL.path
        guard PathContainment.isSameOrInside(url.standardizedFileURL.path, tools) else { return false }
        return isExcluded(root.appendingPathComponent("hooks", isDirectory: true))
    }

    /// The allowlist entries under `~/.cache`, taken from the list itself.
    nonisolated static func dotCacheEntries(home: String) -> [String] {
        whitelistedPrefixes(home: home).filter { PathContainment.isInside($0, "\(home)/.cache") }
    }

    /// `allowlistLinkRefusesDeletion` asked for the entries under `~/.cache`
    /// alone (#420). With `~/.cache` a link to `~/Developer`, the move would take
    /// `~/Developer/uv`, or `~/Developer/opencode`, which could be a clone of
    /// that repository.
    nonisolated static func dotCacheLinkRefusesDeletion(_ url: URL, home: String = cachedHomePath) -> Bool {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix("\(home)/.cache/") else { return false }
        return allowlistLinkRefusesDeletion(standardizedPath: path, home: home)
    }

    // MARK: - Rows reached through a link (#420, #422)

    /// One allowlist entry, with its path below home.
    private nonisolated struct AllowlistEntry: Sendable {
        let path: String
        let relative: String
    }

    /// The allowlist's entries by their first folder below home, so a path is
    /// compared only with the few entries that start the same way.
    private nonisolated static func allowlistEntriesByFirstFolder(home: String) -> [Substring: [AllowlistEntry]] {
        var index: [Substring: [AllowlistEntry]] = [:]
        for path in whitelistedPrefixes(home: home) {
            guard let below = pathBelowHome(path, home: home) else { continue }
            index[Substring(String(firstFolder(of: below))), default: []]
                .append(AllowlistEntry(path: path, relative: String(below)))
        }
        return index
    }

    /// Prebuilt for `cachedHomePath`, like `cachedWhitelistedPrefixes`.
    private nonisolated static let cachedAllowlistEntriesByFirstFolder = allowlistEntriesByFirstFolder(home: cachedHomePath)

    /// `path` below `home`, without the `/` between them. Nil when `path` is
    /// home itself or not under it.
    private nonisolated static func pathBelowHome(_ path: String, home: String) -> Substring? {
        guard let separator = PathContainment.separatorIndex(after: home, in: path) else { return nil }
        let below = path[path.utf8.index(after: separator)...]
        return below.isEmpty ? nil : below
    }

    /// Up to the first `/` byte. See `PathContainment.separatorIndex` for why
    /// this is not a search by character.
    private nonisolated static func firstFolder(of below: Substring) -> Substring {
        let bytes = below.utf8
        return below[..<(bytes.firstIndex(of: UInt8(ascii: "/")) ?? bytes.endIndex)]
    }

    /// The allowlist entry `path` is or sits in, by text alone. Nil for a path no
    /// entry holds, which other rules judge. Compared as bytes, one folder name at
    /// a time, so it finds every path `evaluate` matches with `hasPrefix`, and
    /// also a path whose next name starts with a combining mark.
    nonisolated static func allowlistEntry(containing path: String, home: String = cachedHomePath) -> String? {
        guard let below = pathBelowHome(path, home: home) else { return nil }
        let index = home == cachedHomePath ? cachedAllowlistEntriesByFirstFolder : allowlistEntriesByFirstFolder(home: home)
        let bytes = below.utf8
        return index[firstFolder(of: below)]?.first { entry in
            let relative = entry.relative.utf8
            guard bytes.starts(with: relative) else { return false }
            let end = bytes.index(bytes.startIndex, offsetBy: relative.count)
            return end == bytes.endIndex || bytes[end] == UInt8(ascii: "/")
        }?.path
    }

    /// The simulator's UDID when `url` is exactly `…/CoreSimulator/Devices/{UUID}`.
    /// `FileDeleter` hands such a row to `simctl delete` and never moves its path,
    /// so the link guard below leaves it alone. Both ask here, so the two cannot
    /// drift apart.
    nonisolated static func simulatorDeviceUDID(from url: URL) -> String? {
        let std = url.standardizedFileURL
        let name = std.lastPathComponent
        guard UUID(uuidString: name) != nil else { return nil }
        guard std.deletingLastPathComponent().lastPathComponent == "Devices" else { return nil }
        guard std.path.contains("CoreSimulator/Devices") else { return nil }
        return name
    }

    /// How long `allowlistLinkRefusesDeletion(reuseRecentRead: true)` may answer
    /// from an earlier read of a folder.
    nonisolated static let linkReadLifetime: TimeInterval = 10
    private nonisolated static let recentLinkReadsLimit = 4_000
    private nonisolated static let recentLinkReadsLock = NSLock()
    private nonisolated(unsafe) static var recentLinkReads: [String: (at: TimeInterval, refuses: Bool)] = [:]

    /// The allowlist compares path text. If `~/.gradle` were a link to
    /// `~/Developer`, the row would name `~/.gradle/caches` while the move took
    /// `~/Developer/caches` (#420 for `~/.cache`, #422 for the rest). A path that
    /// is the same as or inside an allowlist entry is refused when the entry, or
    /// any folder above the path up to home, is a link.
    ///
    /// Not refused: a link below that. The last part of a path inside an entry
    /// moves to the Trash as a link, and a link deeper in a folder goes with the
    /// folder. A simulator device is left alone too, because `simctl` removes it
    /// by its UDID and its path is never moved.
    ///
    /// A folder emptied entry by entry is never moved itself, so it can't move
    /// as a link. `~/Library/Logs/DiagnosticReports` as a link would be a row for
    /// another folder, and it is read too.
    ///
    /// A folder that can't be read is refused. One that isn't there is not.
    ///
    /// `isOfferedForCleanup` asks this for every row on each scan flush, on the
    /// main thread. A path in no entry costs a dictionary lookup and reads
    /// nothing. Any other reads each folder above it with `lstat`, about 1 µs for
    /// a row in `~/Library/Caches`. `reuseRecentRead` lets the answer come from a
    /// read of the same folder in the last `linkReadLifetime` seconds. Only the
    /// on-screen filter passes it. A move always reads again.
    nonisolated static func allowlistLinkRefusesDeletion(_ url: URL, home: String = cachedHomePath) -> Bool {
        allowlistLinkRefusesDeletion(standardizedPath: url.standardizedFileURL.path, home: home)
    }

    nonisolated static func allowlistLinkRefusesDeletion(
        standardizedPath path: String,
        home: String = cachedHomePath,
        reuseRecentRead: Bool = false
    ) -> Bool {
        guard let entry = allowlistEntry(containing: path, home: home) else { return false }
        if entry.hasSuffix("/Devices"), simulatorDeviceUDID(from: URL(fileURLWithPath: path)) != nil { return false }
        // The lowest folder that has to be real: the row itself when it is the
        // entry or is emptied entry by entry, else the folder the row sits in.
        let contentsOnly = home == cachedHomePath ? cachedContentsOnlyPrefixes : contentsOnlyPrefixes(home: home)
        return rowReachesThroughLink(
            path,
            readsRowItself: path == entry || contentsOnly.contains(path),
            home: home,
            reuseRecentRead: reuseRecentRead
        )
    }

    /// The walk both link guards share. `readsRowItself` is true for a row that
    /// is the folder its rule names, an allowlist entry or the folder a shape
    /// rule matched, and for a folder emptied entry by entry. Any other row
    /// may be a link itself, so the walk stops at the folder it sits in.
    private nonisolated static func rowReachesThroughLink(
        _ path: String,
        readsRowItself: Bool,
        home: String,
        reuseRecentRead: Bool
    ) -> Bool {
        let folder = readsRowItself ? path : PathContainment.parentFolder(of: path)
        guard reuseRecentRead else { return PathContainment.reachesThroughLink(folder, home: home) }

        let now = ProcessInfo.processInfo.systemUptime
        recentLinkReadsLock.lock()
        let recent = recentLinkReads[folder]
        recentLinkReadsLock.unlock()
        if let recent, now - recent.at < linkReadLifetime { return recent.refuses }

        let refuses = PathContainment.reachesThroughLink(folder, home: home)
        recentLinkReadsLock.lock()
        if recentLinkReads.count >= recentLinkReadsLimit { recentLinkReads.removeAll(keepingCapacity: true) }
        recentLinkReads[folder] = (now, refuses)
        recentLinkReadsLock.unlock()
        return refuses
    }

    // MARK: - Shape-matched rows reached through a link (#424)

    /// The folders the shape rules below look in, relative to home and ending
    /// in `/`. A path under none of them matches none of the rules. The stores
    /// come from their own lists, so a new one is covered when it is added.
    nonisolated static let shapeRuleRoots: [String] = [
        "Library/Application Support/",
        "Library/Containers/",
        "\(CacheDiscoveryPaths.telegramGroupContainerRelative)/",
        "Downloads/",
        ".gem/ruby/",
        ".gradle/",
        "Library/Unity/",
        "\(ClaudeCodeSessionScanPolicy.projectsRelative)/"
    ]
        + ChatAppScanPolicy.extraShapeRuleRoots
        + chromiumUserDataStores.map { "\($0.relative)/" }
        + cliVersionStores.map { "\($0.versions)/" }
        + EditorWorkspaceStoragePolicy.relativeRoots.map { "\($0.relative)/" }

    /// `shapeRuleRoots` by their first folder, so a row in `~/Library/Caches` or
    /// in a project costs one lookup and three comparisons. A root inside
    /// another is left out.
    private nonisolated static let shapeRuleRootsByFirstFolder: [Substring: [String]] = {
        var index: [Substring: [String]] = [:]
        for root in shapeRuleRoots where !shapeRuleRoots.contains(where: { $0 != root && root.hasPrefix($0) }) {
            index[Substring(String(firstFolder(of: root[...]))), default: []].append(root)
        }
        return index
    }()

    /// Every name an Application Support cache row can end in: the cache names
    /// `CacheDiscoveryPaths.isApplicationSupportCachePath` accepts. Crash report
    /// folders are matched by their last two names, and the fixed paths in
    /// `applicationSupportRelativeCachePaths` whole.
    private nonisolated static let applicationSupportCacheFolderNames: Set<String> =
        CacheDiscoveryPaths.applicationSupportDirectCacheNames.union(CacheDiscoveryPaths.chromiumProfileCacheNames)

    /// `path` when it could be a row of `isWhitelistedApplicationSupportCachePath`,
    /// by its names alone. That rule reads the disk and allows only the cache or
    /// crash report folder itself, never a path inside one, so the row is the
    /// folder the rule names. Wider than the rule on purpose: it never reads.
    private nonisolated static func applicationSupportCacheFolder(_ path: String, home: String) -> String? {
        let prefix = "\(home)/Library/Application Support/"
        guard path.hasPrefix(prefix) else { return nil }
        // Split as the rule splits it: the app's folder, then the names it judges.
        let parts = path.dropFirst(prefix.count).split(separator: "/")
        guard parts.count >= 2, let name = parts.last else { return nil }
        if applicationSupportCacheFolderNames.contains(String(name)) { return path }
        if CacheDiscoveryPaths.applicationSupportRelativeCachePaths.contains(parts.dropFirst().joined(separator: "/")) {
            return path
        }
        let isReportFolder = name == CacheDiscoveryPaths.crashpadCompletedName || name == CacheDiscoveryPaths.crashpadPendingName
        return isReportFolder && parts[parts.count - 2] == CacheDiscoveryPaths.crashpadFolderName ? path : nil
    }

    /// The cache folder `isWhitelistedChromiumUserDataCachePath` could allow
    /// `path` for, by its names alone: `<root>/<cache>`, else
    /// `<root>/<profile>/<cache>`.
    private nonisolated static func chromiumUserDataCacheFolder(_ path: String, home: String) -> String? {
        for root in chromiumUserDataRoots(home: home) {
            guard PathContainment.isInside(path, root) else { continue }
            let parts = path.dropFirst(root.count + 1).split(separator: "/", maxSplits: 2)
            guard let first = parts.first else { return nil }
            if parts.count == 1 || CacheDiscoveryPaths.applicationSupportDirectCacheNames.contains(String(first)) {
                return "\(root)/\(first)"
            }
            return "\(root)/\(first)/\(parts[1])"
        }
        return nil
    }

    /// `path` cut after its first `count` names below `prefix`, which it starts with.
    private nonisolated static func firstNames(_ count: Int, of path: String, below prefix: String) -> String {
        prefix + path.dropFirst(prefix.count).split(separator: "/").prefix(count).joined(separator: "/")
    }

    /// Whether `path` is under one of `shapeRuleRoots`. The cheap test every row
    /// gets: no other path can match a shape rule. Compared as bytes, like
    /// `allowlistEntry`. The roots are plain ASCII, so this finds every path a
    /// rule matches with `hasPrefix`.
    private nonisolated static func isUnderShapeRuleRoot(_ path: String, home: String) -> Bool {
        guard let below = pathBelowHome(path, home: home) else { return false }
        let bytes = below.utf8
        return shapeRuleRootsByFirstFolder[firstFolder(of: below)]?.contains { bytes.starts(with: $0.utf8) } == true
    }

    /// The folder a shape rule in `evaluate` names for `path`, by text alone.
    /// Nil for a path none of these rules can allow.
    ///
    /// | Rule | Folder |
    /// | --- | --- |
    /// | `isWhitelistedApplicationSupportCachePath` | the cache or crash report folder, which is the row |
    /// | `isWhitelistedChromiumUserDataCachePath` | the cache folder |
    /// | `isWhitelistedContainerCachePath` | `Containers/<id>/Data/Library/Caches` |
    /// | `isWhitelistedTelegramMediaCachePath` | `account-*/postbox/media` |
    /// | `isWhitelistedGemDownloadCachePath` | `~/.gem/ruby/<version>/cache` |
    /// | `isWhitelistedUnityAssetStorePath` | `~/Library/Unity/Asset Store-<n>.x` |
    /// | `isWhitelistedUnfinishedDownloadPath` | the entry in `~/Downloads` |
    /// | `isWhitelistedEditorWorkspaceStorageEntry` | the entry in `workspaceStorage` |
    /// | `isWhitelistedOldCLIVersionPath` | the version entry |
    /// | `gradleLeftover` | the folder |
    /// | `VNProjectScanPolicy.isProjectPath` | the project folder |
    /// | `ClaudeCodeSessionScanPolicy.isWhitelistedPath` | the project's session folder, or the session |
    /// | `ChatAppScanPolicy.isWhitelistedPath` | the chat app's cache or log folder |
    ///
    /// The first two rules read the disk, so they are matched here by their
    /// names. The rest are text and are asked themselves.
    ///
    /// The folder is found the way the rules split a path, by character. That
    /// only decides whether the row is the named folder. The folders above the
    /// row are found as bytes by the walk (`PathContainment.parentFolder`), so
    /// a name that starts with a combining mark hides none of them.
    nonisolated static func shapeMatchedFolder(containing path: String, home: String = cachedHomePath) -> String? {
        guard isUnderShapeRuleRoot(path, home: home) else { return nil }
        if let folder = ChatAppScanPolicy.matchedFolder(containing: path, home: home) { return folder }
        if let folder = applicationSupportCacheFolder(path, home: home) { return folder }
        if let folder = chromiumUserDataCacheFolder(path, home: home) { return folder }
        if isWhitelistedContainerCachePath(path, home: home) {
            return firstNames(4, of: path, below: "\(home)/Library/Containers/")
        }
        if let parts = telegramGroupContainerRelativeParts(path, home: home),
           let start = telegramMediaSuffixStart(parts) {
            return firstNames(start + 3, of: path, below: "\(home)/\(CacheDiscoveryPaths.telegramGroupContainerRelative)/")
        }
        if isWhitelistedGemDownloadCachePath(path, home: home) {
            return firstNames(2, of: path, below: "\(home)/.gem/ruby/")
        }
        if isWhitelistedUnityAssetStorePath(path, home: home) {
            return firstNames(1, of: path, below: "\(home)/\(unityFolderRelative)/")
        }
        if isWhitelistedUnfinishedDownloadPath(path, home: home) {
            return firstNames(1, of: path, below: "\(home)/Downloads/")
        }
        if isWhitelistedEditorWorkspaceStorageEntry(path, home: home) { return path }
        if let match = cliVersion(containing: path, home: home) { return "\(match.versionsRoot)/\(match.version)" }
        if gradleLeftover(at: path, home: home) != nil { return path }
        if VNProjectScanPolicy.isProjectPath(path, home: home) { return path }
        if ClaudeCodeSessionScanPolicy.isWhitelistedPath(path, home: home) { return path }
        return nil
    }

    /// The rules in `evaluate` that allow a path by its shape compare path text,
    /// like the allowlist. If an app's `Crashpad` folder were a link to
    /// `~/Documents`, the row would name `Crashpad/completed` while the move
    /// took `~/Documents/completed` (#424). A path one of the rules in
    /// `shapeMatchedFolder` can allow is refused when the folder the rule
    /// names, or any folder above the path up to home, is a link.
    ///
    /// Not refused: a link below that. The last part of a path inside the named
    /// folder moves to the Trash as a link, like an entry in Telegram's `media`
    /// or a child of a container's `Caches`. `media` itself is emptied entry by
    /// entry and never moved, so as a link it is refused.
    ///
    /// The links macOS makes in every app container (`Data/Desktop`,
    /// `Data/Library/Fonts` and the rest) are not on the way to
    /// `Data/Library/Caches`, so a Mac with no link of the user's own is offered
    /// what it was.
    ///
    /// `isOfferedForCleanup` asks this for every row on each scan flush, on the
    /// main thread. A path under none of `shapeRuleRoots` costs a dictionary
    /// lookup and reads nothing. Finding the named folder of a path that is
    /// under one costs more than the `lstat` walk does, so `reuseRecentRead`
    /// keeps the answer for the path itself, for `linkReadLifetime` seconds.
    /// Only the on-screen filter passes it. A move always reads again.
    nonisolated static func shapeLinkRefusesDeletion(_ url: URL, home: String = cachedHomePath) -> Bool {
        shapeLinkRefusesDeletion(standardizedPath: url.standardizedFileURL.path, home: home)
    }

    nonisolated static func shapeLinkRefusesDeletion(
        standardizedPath path: String,
        home: String = cachedHomePath,
        reuseRecentRead: Bool = false
    ) -> Bool {
        guard isUnderShapeRuleRoot(path, home: home) else { return false }
        /// Read from the disk now.
        func refusesNow() -> Bool? {
            guard let folder = shapeMatchedFolder(containing: path, home: home) else { return nil }
            // Telegram's `media` is emptied entry by entry and never moved, so
            // it can't move as a link. It is the named folder, and is asked
            // again here so the two can't drift apart.
            return rowReachesThroughLink(
                path,
                readsRowItself: path == folder
                    || isTelegramMediaCacheDirectory(path, home: home)
                    || ChatAppScanPolicy.isChatAppTargetDirectory(path, home: home),
                home: home,
                reuseRecentRead: false
            )
        }
        guard reuseRecentRead else { return refusesNow() ?? false }

        let now = ProcessInfo.processInfo.systemUptime
        recentLinkReadsLock.lock()
        let recent = recentShapeAnswers[path]
        recentLinkReadsLock.unlock()
        if let recent, now - recent.at < linkReadLifetime { return recent.refuses }

        // A path no rule matches is kept too. That answer is text alone, so it
        // never changes.
        let refuses = refusesNow() ?? false
        recentLinkReadsLock.lock()
        if recentShapeAnswers.count >= recentLinkReadsLimit { recentShapeAnswers.removeAll(keepingCapacity: true) }
        recentShapeAnswers[path] = (now, refuses)
        recentLinkReadsLock.unlock()
        return refuses
    }

    /// Recent answers of `shapeLinkRefusesDeletion`, by the row's own path.
    /// Kept apart from `recentLinkReads`, whose keys are folders: a row that is
    /// a link is not refused, while a folder that is a link refuses what is in it.
    private nonisolated(unsafe) static var recentShapeAnswers: [String: (at: TimeInterval, refuses: Bool)] = [:]

    private nonisolated(unsafe) static var offeredForCleanupCache: [String: Bool] = [:]
    /// Moves on with each clear, so a verdict that started before it is not kept.
    private nonisolated(unsafe) static var offeredForCleanupGeneration = 0
    private nonisolated static let offeredForCleanupLock = NSLock()
    nonisolated static let offeredForCleanupCacheLimit = 20_000

    /// Drops every cached verdict. Called when the folders the user added for
    /// Dev Projects change (#318), since `evaluate` reads that list.
    nonisolated static func clearOfferedForCleanupCache() {
        offeredForCleanupLock.lock()
        offeredForCleanupCache.removeAll(keepingCapacity: true)
        offeredForCleanupGeneration &+= 1
        offeredForCleanupLock.unlock()
    }

    /// How many verdicts are cached. For tests.
    nonisolated static var offeredForCleanupCacheCount: Int {
        offeredForCleanupLock.lock()
        defer { offeredForCleanupLock.unlock() }
        return offeredForCleanupCache.count
    }

    nonisolated static func filterCacheItems(_ items: [CacheItem]) -> [CacheItem] {
        items.compactMap(filterCacheItem)
    }

    nonisolated static func filterCacheItem(_ item: CacheItem) -> CacheItem? {
        let locations = item.locations.filter { isOfferedForCleanup($0.path) }
        guard !locations.isEmpty else { return nil }
        guard locations.count != item.locations.count else { return item }
        return item.withLocations(locations)
    }

    nonisolated static func devToolFilteredToOfferedCleanup(_ tool: DevTool) -> DevTool? {
        let paths = tool.paths.filter { isOfferedForCleanup($0) }
        guard !paths.isEmpty else { return nil }

        let allowedKeys = Set(paths.map { $0.standardizedFileURL.path })
        let pathSizes = tool.pathSizeBytesByPath.filter { allowedKeys.contains($0.key) }
        let sizedBytes = pathSizes.values.reduce(Int64(0), +)
        let sizeBytes = sizedBytes > 0 ? sizedBytes : (pathSizes.isEmpty ? tool.sizeBytes : 0)
        let stillDetected = !paths.isEmpty && (sizeBytes > 0 || pathSizes.isEmpty)

        return DevTool(
            definitionKey: tool.definitionKey,
            toolName: tool.toolName,
            paths: paths.map(\.standardizedFileURL),
            sizeBytes: sizeBytes,
            pathSizeBytesByPath: pathSizes,
            lastModified: tool.lastModified,
            isSelected: tool.isSelected && stillDetected,
            isDetected: stillDetected,
            safetyInfo: tool.safetyInfo,
            reinstallSafety: tool.reinstallSafety
        )
    }

    nonisolated static func projectGroupFilteredToOfferedCleanup(_ group: ProjectGroup) -> ProjectGroup? {
        let artifacts = group.artifacts.filter { isOfferedForCleanup($0.path) }
        guard !artifacts.isEmpty else { return nil }
        guard artifacts.count != group.artifacts.count else { return group }
        return ProjectGroup(
            displayName: group.displayName,
            rootPath: group.rootPath,
            inferredTypes: group.inferredTypes,
            artifacts: artifacts,
            repositoryRoot: group.repositoryRoot
        )
    }

    nonisolated static func simulatorFilteredToOfferedCleanup(_ device: SimulatorDevice) -> SimulatorDevice? {
        guard isOfferedForCleanup(device.folderURL) else { return nil }
        return device
    }

    /// Paths where only children may be removed; the directory itself must remain.
    nonisolated static func contentsOnlyPrefixes(home: String) -> [String] {
        [
            "\(home)/Library/Logs",
            "\(home)/Library/Logs/DiagnosticReports",
            "\(home)/Library/Caches"
        ]
    }

    /// Prebuilt for `cachedHomePath`, like `cachedWhitelistedPrefixes`.
    private nonisolated static let cachedContentsOnlyPrefixes: [String] = contentsOnlyPrefixes(home: cachedHomePath)

    nonisolated static func requiresAdminPrivileges(for url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return systemCacheDeletionPrefixes.contains { prefix in
            PathContainment.isSameOrInside(path, prefix)
        }
    }

    nonisolated static func shouldDeleteContentsOnly(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let home = cachedHomePath
        if contentsOnlyPrefixes(home: home).contains(path) { return true }
        // Clear the Telegram media cache's contents but leave the `media`
        // directory itself (and everything above it) in place.
        if isTelegramMediaCacheDirectory(path, home: home) { return true }
        if ChatAppScanPolicy.isChatAppTargetDirectory(path, home: home) { return true }
        // Claude Code keeps the project's `memory` beside its sessions, so the
        // folder is never moved whole (#597).
        if ClaudeCodeSessionScanPolicy.isProjectPath(path, home: home) { return true }
        return false
    }

    nonisolated static func isProtectedSystemCache(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let home = cachedHomePath
        let cachesPrefix = "\(home)/Library/Caches"
        let path = standardized.path
        guard PathContainment.isInside(path, cachesPrefix) else { return false }

        let relative = String(path.dropFirst(cachesPrefix.count + 1))
        let topFolder = relative.split(separator: "/").first.map(String.init) ?? ""
        return isProtectedSystemCacheFolderName(topFolder)
    }

    /// Whether a `~/Library/Caches` top-level folder name is protected, by exact
    /// match or by identity/auth/payment fragment.
    nonisolated static func isProtectedSystemCacheFolderName(_ folderName: String) -> Bool {
        if protectedSystemCacheFolderNames.contains(folderName) { return true }
        if hasProtectedCacheFolderPrefix(folderName) { return true }
        let lower = folderName.lowercased()
        return protectedSystemCacheFolderFragments.contains { lower.contains($0) }
    }

    nonisolated static func isProtectedLogFolder(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let home = cachedHomePath
        let logsPrefix = "\(home)/Library/Logs"
        let path = standardized.path
        guard PathContainment.isSameOrInside(path, logsPrefix) else { return false }

        let relative = path == logsPrefix ? "" : String(path.dropFirst(logsPrefix.count + 1))
        let topFolder = relative.split(separator: "/").first.map(String.init) ?? ""
        return protectedLogFolderNames.contains(topFolder)
    }

    nonisolated static func isProtectedAppContainer(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let home = cachedHomePath
        let containersPrefix = "\(home)/Library/Containers/"
        let path = standardized.path
        guard path.hasPrefix(containersPrefix) else { return false }

        let relative = String(path.dropFirst(containersPrefix.count))
        guard let bundleID = relative.split(separator: "/").first.map(String.init) else {
            return false
        }
        return isProtectedContainerBundleID(bundleID)
    }

    /// A cache folder in an app's Application Support folder, in the shape
    /// `CacheDiscoveryPaths.isApplicationSupportCachePath` describes. The folder
    /// name alone used to be enough, at any depth and in any app (#130, #226).
    nonisolated static func isWhitelistedApplicationSupportCachePath(_ path: String, home: String) -> Bool {
        let prefix = "\(home)/Library/Application Support/"
        guard path.hasPrefix(prefix) else { return false }

        let parts = String(path.dropFirst(prefix.count)).split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return false }

        let appRoot = URL(fileURLWithPath: prefix + parts[0], isDirectory: true)
        return CacheDiscoveryPaths.isApplicationSupportCachePath(Array(parts.dropFirst()), appRoot: appRoot)
    }

    /// Chromium "User Data" folders outside Application Support whose cache
    /// folders Purge offers, with the Dev Tools row each one is shown as. Only
    /// the caches inside are ever allowed: the profile next to them holds
    /// cookies, saved passwords, history and extensions.
    nonisolated static let chromiumUserDataStores: [(relative: String, label: String)] = [
        // The browser Antigravity drives for web tasks.
        (".gemini/antigravity-browser-profile", "Antigravity Browser Cache")
    ]

    nonisolated static func chromiumUserDataRoots(home: String) -> [String] {
        chromiumUserDataStores.map { "\(home)/\($0.relative)" }
    }

    /// Whether `path` is a cache folder inside one of `chromiumUserDataRoots`, or
    /// a descendant of one: `<root>/<cache name>` or `<root>/<profile>/<cache name>`,
    /// the same shape `CacheDiscoveryPaths.chromiumUserDataCacheURLs` lists. The
    /// root, a profile folder, its `Service Worker` folder and everything else in
    /// it are refused.
    nonisolated static func isWhitelistedChromiumUserDataCachePath(_ path: String, home: String) -> Bool {
        for root in chromiumUserDataRoots(home: home) {
            guard PathContainment.isInside(path, root) else { continue }
            let parts = String(path.dropFirst(root.count + 1)).split(separator: "/").map(String.init)
            // The cache folder itself, or anything inside one, in the shape
            // `CacheDiscoveryPaths.chromiumUserDataCacheURLs` lists.
            let userData = URL(fileURLWithPath: root, isDirectory: true)
            return (1...min(2, max(parts.count, 1))).contains { depth in
                CacheDiscoveryPaths.isChromiumUserDataCachePath(Array(parts.prefix(depth)), userData: userData)
            }
        }
        return false
    }

    nonisolated static func isWhitelistedContainerCachePath(_ path: String, home: String) -> Bool {
        let containersPrefix = "\(home)/Library/Containers/"
        guard path.hasPrefix(containersPrefix) else { return false }
        guard path.contains("/Data/Library/Caches") else { return false }

        let relative = String(path.dropFirst(containersPrefix.count))
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count >= 4,
              parts[1] == "Data",
              parts[2] == "Library",
              parts[3] == "Caches" else { return false }
        if isProtectedContainerBundleID(parts[0]) { return false }
        return true
    }

    /// Split of a Telegram Group Container path into the segments below
    /// `.../6N38VWS5BX.ru.keepcoder.Telegram/`. Returns `nil` when `path` is not
    /// inside that container at all.
    private nonisolated static func telegramGroupContainerRelativeParts(
        _ path: String,
        home: String
    ) -> [String]? {
        let groupRoot = "\(home)/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/"
        guard path.hasPrefix(groupRoot) else { return nil }
        let relative = String(path.dropFirst(groupRoot.count))
        guard !relative.isEmpty else { return nil }
        return relative.split(separator: "/").map(String.init)
    }

    /// Index at which the `account-*/postbox/media` suffix starts within a
    /// container-relative split, or `nil` when the split never reaches it.
    ///
    /// Most installs nest accounts under a distribution channel (`stable`,
    /// `appstore`); some place `account-*` directly at the container root, so
    /// that segment is optional. Nothing deeper is searched: the suffix must
    /// begin at the root or one level below it, which keeps the match anchored
    /// to the real layout rather than any `account-*/postbox/media` triple that
    /// happens to appear further down.
    private nonisolated static func telegramMediaSuffixStart(_ parts: [String]) -> Int? {
        for start in 0...1 where parts.count >= start + 3 {
            guard parts[start].hasPrefix("account-"),
                  parts[start + 1] == "postbox",
                  parts[start + 2] == "media" else { continue }
            return start
        }
        return nil
    }

    /// Whether `path` is the Telegram `.../account-*/postbox/media` cache
    /// directory itself, or a descendant of it.
    ///
    /// The account database lives directly in `postbox`, so touching anything
    /// shallower would log the user out or lose local data. Authorization
    /// requires the full `account-*/postbox/media` suffix — `postbox` itself,
    /// `postbox/db`, and every ancestor can never match.
    nonisolated static func isWhitelistedTelegramMediaCachePath(_ path: String, home: String) -> Bool {
        guard let parts = telegramGroupContainerRelativeParts(path, home: home) else { return false }
        // [channel/] account-* / postbox / media  (media itself, or a descendant)
        return telegramMediaSuffixStart(parts) != nil
    }

    /// Whether `path` is exactly the Telegram `media` directory (not a
    /// descendant). Used to clean the directory's contents while leaving the
    /// `media` directory itself in place.
    nonisolated static func isTelegramMediaCacheDirectory(_ path: String, home: String) -> Bool {
        guard let parts = telegramGroupContainerRelativeParts(path, home: home),
              let start = telegramMediaSuffixStart(parts) else { return false }
        return parts.count == start + 3
    }

    /// Spotify's cache folder and the folder that holds its offline downloads.
    nonisolated static func spotifyCachePath(home: String) -> String {
        "\(home)/Library/Caches/com.spotify.client"
    }

    nonisolated static func spotifyOfflineStoragePath(home: String) -> String {
        "\(home)/Library/Application Support/Spotify/PersistentCache/Storage"
    }

    /// `offline.bnk` exists even with nothing downloaded, so only a file over a
    /// kilobyte counts (the signal Mole uses too). Cheap enough for every call; the
    /// slower check for downloaded track files runs once per scan, in
    /// `spotifyHasOfflineTrackFiles`.
    nonisolated static func spotifyOfflineIndexShowsDownloads(home: String) -> Bool {
        let index = spotifyOfflineStoragePath(home: home) + "/offline.bnk"
        guard let size = (try? FileManager.default.attributesOfItem(atPath: index))?[.size] as? NSNumber else {
            return false
        }
        return size.intValue > 1024
    }

    /// Downloaded tracks are stored as encrypted `*.file` blobs.
    nonisolated static func spotifyHasOfflineTrackFiles(home: String) -> Bool {
        let storage = URL(fileURLWithPath: spotifyOfflineStoragePath(home: home), isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: storage,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return false }
        for case let url as URL in enumerator where url.pathExtension == "file" {
            return true
        }
        return false
    }

    /// The Spotify cache is offered only when the user has nothing downloaded for
    /// offline listening; Mole learned that clearing it can take offline songs too.
    nonisolated static func spotifyOfflineMusicRefusesDeletion(_ url: URL) -> Bool {
        let home = cachedHomePath
        let cache = spotifyCachePath(home: home)
        let path = url.standardizedFileURL.path
        guard PathContainment.isSameOrInside(path, cache) else { return false }
        return spotifyOfflineIndexShowsDownloads(home: home)
    }

    /// Where the Cursor app installs its own copy of the agent CLI, with the same
    /// `.local` layout as the one in the home folder (#323).
    nonisolated static let cursorAgentWorkerCLI =
        "Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/agent-cli"

    /// Which entries in a CLI's versions folder are versions.
    nonisolated enum CLIVersionEntry: Equatable, Sendable {
        /// The folder holds only versions, so every entry is one (Claude Code,
        /// Cursor Agent).
        case anyName
        /// A generic downloads folder. Only a plain file named
        /// `grok-<version>` or `grok-<version>-macos-<arch>` is a version, never
        /// a link, a folder, a partial download or a manifest.
        case grokBinary

        /// Whether `name` is a version by its name alone.
        func matches(name: String) -> Bool {
            switch self {
            case .anyName:
                return !name.isEmpty
            case .grokBinary:
                return Self.isGrokBinaryName(name)
            }
        }

        /// Whether the entry `name` in `versionsRoot` is a version, by its name
        /// and by what is on disk.
        func accepts(name: String, in versionsRoot: String) -> Bool {
            guard matches(name: name) else { return false }
            switch self {
            case .anyName:
                return true
            case .grokBinary:
                let url = URL(fileURLWithPath: versionsRoot, isDirectory: true).appendingPathComponent(name)
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                    return false
                }
                return values.isRegularFile == true && values.isSymbolicLink != true
            }
        }

        /// `grok-1.0.13` or `grok-1.0.13-macos-aarch64`: digits and dots, starting
        /// and ending with a digit, then an optional `-macos-<arch>`.
        static func isGrokBinaryName(_ name: String) -> Bool {
            guard name.hasPrefix("grok-") else { return false }
            var rest = Substring(name.dropFirst("grok-".count))
            if let range = rest.range(of: "-macos-") {
                let arch = rest[range.upperBound...]
                guard !arch.isEmpty, arch.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
                    return false
                }
                rest = rest[..<range.lowerBound]
            }
            guard let first = rest.first, let last = rest.last,
                  first.isASCII, first.isNumber, last.isASCII, last.isNumber,
                  rest.contains("."), !rest.contains("..") else { return false }
            return rest.allSatisfy { ($0.isASCII && $0.isNumber) || $0 == "." }
        }
    }

    /// AI coding CLIs that install each version side by side: the folder of versions,
    /// the command whose symlink points at the version in use, the Dev Tools row,
    /// and which entries in the folder are versions.
    nonisolated static let cliVersionStores: [
        (versions: String, command: String, label: String, entry: CLIVersionEntry)
    ] = [
        (".local/share/claude/versions", ".local/bin/claude", "Old Claude Code Versions", .anyName),
        (".local/share/cursor-agent/versions", ".local/bin/cursor-agent", "Old Cursor Agent Versions", .anyName),
        ("\(cursorAgentWorkerCLI)/.local/share/cursor-agent/versions",
         "\(cursorAgentWorkerCLI)/.local/bin/cursor-agent", "Old Cursor Agent Versions", .anyName),
        // Grok keeps every binary it downloaded and points its command at one.
        // The folder is a generic downloads folder, so only its binaries count.
        (".grok/downloads", ".grok/bin/grok", "Old Grok Versions", .grokBinary)
    ]

    /// The version folder or file `path` belongs to, with its store. Nil for an
    /// entry the store doesn't count as a version, and for anything inside an
    /// entry of a store whose versions are single files.
    nonisolated static func cliVersion(
        containing path: String,
        home: String
    ) -> (versionsRoot: String, command: String, version: String, entry: CLIVersionEntry)? {
        for store in cliVersionStores {
            let root = "\(home)/\(store.versions)"
            guard PathContainment.isInside(path, root) else { continue }
            let parts = path.dropFirst(root.count + 1).split(separator: "/")
            // A hidden entry is never a version. Cursor's `.tmp-*` unfinished
            // installs sit here, and `OldToolVersionScanPolicy` gates them by age.
            guard let version = parts.first.map(String.init),
                  !version.hasPrefix("."),
                  store.entry.matches(name: version) else { return nil }
            if store.entry == .grokBinary, parts.count != 1 { return nil }
            return (root, "\(home)/\(store.command)", version, store.entry)
        }
        return nil
    }

    /// The versions to keep: the one the command runs, and the newest, in case an
    /// update has installed it and not yet switched the link. Only entries that
    /// `entry` accepts count toward the newest, so a manifest or partial download
    /// never stands in for it. Nil when the command cannot be read or points at
    /// something that is not a version, and then nothing is offered.
    nonisolated static func keptCLIVersions(
        versionsRoot: String,
        command: String,
        entry: CLIVersionEntry = .anyName
    ) -> Set<String>? {
        guard let inUse = cliVersionInUse(versionsRoot: versionsRoot, command: command),
              entry.matches(name: inUse) else {
            return nil
        }
        var kept: Set<String> = [inUse]
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: versionsRoot)) ?? [])
            .filter { !$0.hasPrefix(".") && entry.accepts(name: $0, in: versionsRoot) }
        if let newest = all.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) {
            kept.insert(newest)
        }
        return kept
    }

    /// The entry in `versionsRoot` the `command` symlink points at, or into. Nil
    /// when the command is not a link or points anywhere else.
    nonisolated static func cliVersionInUse(versionsRoot: String, command: String) -> String? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: command) else { return nil }
        let resolved = URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: command).deletingLastPathComponent())
            .standardizedFileURL.path
        guard PathContainment.isInside(resolved, versionsRoot) else { return nil }
        return resolved.dropFirst(versionsRoot.count + 1).split(separator: "/").first.map(String.init)
    }

    nonisolated static func isWhitelistedOldCLIVersionPath(_ path: String, home: String) -> Bool {
        cliVersion(containing: path, home: home) != nil
    }

    nonisolated static func oldCLIVersionRefusesDeletion(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        guard let match = cliVersion(containing: path, home: cachedHomePath) else { return false }
        // A link, folder or other entry by a version's name stays.
        guard match.entry.accepts(name: match.version, in: match.versionsRoot) else { return true }
        guard let kept = keptCLIVersions(
            versionsRoot: match.versionsRoot,
            command: match.command,
            entry: match.entry
        ) else {
            return true
        }
        return kept.contains(match.version)
    }

    /// Mail can be writing an attachment it just opened.
    nonisolated static func mailRunningRefusesDeletion(_ url: URL) -> Bool {
        let downloads = "\(cachedHomePath)/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
        let path = url.standardizedFileURL.path
        guard PathContainment.isSameOrInside(path, downloads) else { return false }
        return isAppRunning(bundleID: "com.apple.mail")
    }

    nonisolated static func isAppRunning(bundleID: String) -> Bool {
        #if canImport(AppKit)
        return NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
        #else
        return false
        #endif
    }

    /// What Gradle leaves behind that it never reads again (#323). Folders, not the
    /// files in them, so a clean lists a handful of lines instead of one per log.
    nonisolated enum GradleLeftover: Equatable, Sendable {
        /// `~/.gradle/daemon/<version>`: one Gradle version's daemon logs and its
        /// registry of running daemons, which Gradle writes again when one starts.
        case daemonFolder
        /// `~/.gradle/.tmp`, Gradle's temp folder.
        case temporaryFolder
    }

    /// Nothing in the temp folder may be younger than this. A download in progress,
    /// or a worker that has just read its class path, is minutes old.
    nonisolated static let gradleTemporaryFileMinimumAge: TimeInterval = 7 * 24 * 60 * 60

    /// The leftover `path` is, by its place alone. `~/.gradle/daemon` itself, the
    /// files inside these folders, the JDKs and everything else in `~/.gradle` are
    /// never one.
    nonisolated static func gradleLeftover(at path: String, home: String) -> GradleLeftover? {
        if path == "\(home)/.gradle/.tmp" { return .temporaryFolder }
        let daemonRoot = "\(home)/.gradle/daemon/"
        guard path.hasPrefix(daemonRoot) else { return nil }
        let version = path.dropFirst(daemonRoot.count)
        // Gradle names each one for its version (`8.10.2`, `9.0-rc-1`), so it starts
        // with a digit. `CACHEDIR.TAG` and stray files next to them never do.
        guard let first = version.first, ("0"..."9").contains(first), !version.contains("/") else { return nil }
        return .daemonFolder
    }

    /// The pids in a version folder's `daemon-<pid>.out.log` names. Nil when the
    /// folder can't be listed.
    nonisolated static func gradleDaemonPids(in versionFolder: URL) -> [Int32]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: versionFolder.path) else { return nil }
        return names.compactMap { name in
            guard name.hasPrefix("daemon-"), name.hasSuffix(".out.log") else { return nil }
            let digits = name.dropFirst("daemon-".count).dropLast(".out.log".count)
            guard !digits.isEmpty, digits.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
            return Int32(digits)
        }
    }

    /// A version folder stays while any daemon whose log is in it may still run
    /// (`isGradleDaemonRunning`). The temp folder stays while any
    /// Gradle daemon runs, and while anything directly in it changed in the last
    /// week. `~/.gradle`, `~/.gradle/daemon` and the folder itself must be real
    /// folders, not links, and anything that can't be read keeps the folder.
    nonisolated static func gradleLeftoverRefusesDeletion(
        _ url: URL,
        home: String = cachedHomePath,
        now: Date = Date(),
        isRunning: (Int32) -> Bool = isGradleDaemonRunning
    ) -> Bool {
        let standardized = url.standardizedFileURL
        guard let leftover = gradleLeftover(at: standardized.path, home: home) else { return false }
        let gradle = URL(fileURLWithPath: "\(home)/.gradle", isDirectory: true)
        let daemonRoot = gradle.appendingPathComponent("daemon", isDirectory: true)

        /// A folder, not a link to one and not a file.
        func isRealFolder(_ folder: URL) -> Bool {
            guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                return false
            }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
        /// True when a logged daemon may still run, or the folder can't be listed.
        func hasRunningDaemon(_ versionFolder: URL) -> Bool {
            guard let pids = gradleDaemonPids(in: versionFolder) else { return true }
            return pids.contains(where: isRunning)
        }

        switch leftover {
        case .daemonFolder:
            guard isRealFolder(gradle), isRealFolder(daemonRoot), isRealFolder(standardized) else { return true }
            return hasRunningDaemon(standardized)
        case .temporaryFolder:
            guard isRealFolder(gradle), isRealFolder(standardized) else { return true }
            // No daemon folder at all means no daemon has ever run.
            if FileManager.default.fileExists(atPath: daemonRoot.path) {
                guard isRealFolder(daemonRoot),
                      let versions = try? FileManager.default.contentsOfDirectory(atPath: daemonRoot.path) else {
                    return true
                }
                for version in versions where !version.hasPrefix(".") {
                    let folder = daemonRoot.appendingPathComponent(version, isDirectory: true)
                    if isRealFolder(folder), hasRunningDaemon(folder) { return true }
                }
            }
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: standardized.path) else {
                return true
            }
            let checked = [standardized] + entries.map { standardized.appendingPathComponent($0) }
            for entry in checked {
                guard let modified = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate else { return true }
                if now.timeIntervalSince(modified) < gradleTemporaryFileMinimumAge { return true }
            }
            return false
        }
    }

    /// Whether `pid` may still be a Gradle daemon: a process with it exists and runs
    /// `java`, or can't be read. macOS hands old pids to new processes, and one
    /// Siri took on this Mac would otherwise hold a whole version folder back.
    nonisolated static func isGradleDaemonRunning(_ pid: Int32) -> Bool {
        guard isProcessRunning(pid) else { return false }
        guard pid > 0, let path = ProcessWorkingDirectories.executablePath(of: pid) else { return true }
        return URL(fileURLWithPath: path).lastPathComponent == "java"
    }

    /// True when a process with `pid` exists, ours or not.
    nonisolated static func isProcessRunning(_ pid: Int32) -> Bool {
        guard pid > 0 else { return true }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// clang's module cache in the per-user cache folder, which command-line
    /// `clang`, `swiftc` and Swift scripts use when no other is named; Xcode builds
    /// use the one in DerivedData. Compiled module files only, rebuilt on the next
    /// compile (#323). Both spellings of `/var` are listed, since a walk reports
    /// `/private/var` and a standardized path `/var`.
    nonisolated static let clangModuleCachePaths: [String] = {
        guard let base = darwinUserCacheDirectory() else { return [] }
        let path = URL(fileURLWithPath: base, isDirectory: true)
            .appendingPathComponent("clang/ModuleCache", isDirectory: true).path
        return bothVarSpellings(of: path)
    }()

    /// Whether `path` is the clang module cache, or inside it, under either
    /// spelling of `/var`. Nothing else in the per-user cache folder is.
    nonisolated static func isWhitelistedClangModuleCachePath(
        _ path: String,
        cachePaths: [String] = clangModuleCachePaths
    ) -> Bool {
        cachePaths.contains { PathContainment.isSameOrInside(path, $0) }
    }

    /// `getconf DARWIN_USER_CACHE_DIR`: `/var/folders/<xx>/<id>/C/`.
    nonisolated static func darwinUserCacheDirectory() -> String? {
        let length = confstr(_CS_DARWIN_USER_CACHE_DIR, nil, 0)
        guard length > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, length) > 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        // Never a cache folder that is not the per-user one under /var/folders.
        guard path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/") else { return nil }
        return path
    }

    /// `path` as both `/var/...` and `/private/var/...` when it is under either;
    /// any other path as it is.
    nonisolated static func bothVarSpellings(of path: String) -> [String] {
        if path.hasPrefix("/private/var/") { return [path, String(path.dropFirst("/private".count))] }
        if path.hasPrefix("/var/") { return [path, "/private" + path] }
        return [path]
    }

    /// Unfinished downloads sitting directly in ~/Downloads: Chrome's
    /// `.crdownload`, Firefox's `.part`, Safari's `.download` bundle, and
    /// Parallels' `.prlupd-part`. Large Files labels the same set.
    nonisolated static let unfinishedDownloadExtensions: Set<String> = ["crdownload", "part", "download", "prlupd-part"]

    /// Only Safari's `.download` is a folder. The others are single files, so
    /// for them only the entry itself is allowed, never a path below it: a
    /// folder named `Notes.part` holds the user's files, not a download.
    nonisolated static let unfinishedDownloadFolderExtensions: Set<String> = ["download"]

    nonisolated static func isWhitelistedUnfinishedDownloadPath(_ path: String, home: String) -> Bool {
        let downloads = "\(home)/Downloads/"
        guard path.hasPrefix(downloads) else { return false }
        let parts = path.dropFirst(downloads.count).split(separator: "/")
        guard let name = parts.first.map(String.init) else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        guard unfinishedDownloadExtensions.contains(ext), name.count > ext.count + 1 else { return false }
        return parts.count == 1 || unfinishedDownloadFolderExtensions.contains(ext)
    }

    /// One running app, reduced to the paths needed to see which framework it loaded.
    nonisolated struct RunningProcessPaths: Equatable, Sendable {
        var bundlePath: String?
        var executablePath: String?
    }

    /// `.../Versions/<version>/...` → `<version>`. `Current` is not a version folder.
    nonisolated static func frameworkVersion(in path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.lastIndex(of: "Versions"), index + 1 < parts.count else {
            return nil
        }
        let version = parts[index + 1]
        guard !version.isEmpty, version != "Current" else { return nil }
        return version
    }

    /// Outer `.app` bundle that contains this path. Helper `.app` bundles nested
    /// under `Versions/` are ignored so Chrome helpers still map to Chrome itself.
    nonisolated static func browserAppPath(containing path: String) -> String? {
        var accumulated = ""
        for part in path.split(separator: "/").map(String.init) {
            accumulated += "/" + part
            if part.hasSuffix(".app") { return accumulated }
        }
        return nil
    }

    /// Whether `appPath` is running, and which `Versions/<version>` folders its
    /// processes are executing from.
    nonisolated static func loadedFrameworkVersions(
        inAppPath appPath: String,
        processes: [RunningProcessPaths]
    ) -> (appIsRunning: Bool, versions: Set<String>) {
        let prefix = appPath.hasSuffix("/") ? appPath : appPath + "/"
        var appIsRunning = false
        var versions = Set<String>()
        for process in processes {
            for path in [process.bundlePath, process.executablePath].compactMap({ $0 }) {
                guard path == appPath || path.hasPrefix(prefix) else { continue }
                appIsRunning = true
                if let version = frameworkVersion(in: path) {
                    versions.insert(version)
                }
            }
        }
        return (appIsRunning, versions)
    }

    /// A leftover framework version may be cleaned only when nothing is executing
    /// from it. `Current`'s target is never a leftover. If the browser is running
    /// but no process path revealed a version, refuse every leftover: a long-lived
    /// browser keeps its old framework mapped, and guessing would delete it.
    nonisolated static func shouldOfferStaleFrameworkVersion(
        version: String,
        currentVersion: String?,
        loadedVersions: Set<String>,
        appIsRunning: Bool
    ) -> Bool {
        guard version != "Current" else { return false }
        if let currentVersion, version == currentVersion { return false }
        if loadedVersions.contains(version) { return false }
        if appIsRunning && loadedVersions.isEmpty { return false }
        return true
    }

    /// `<Name> Framework.framework`, the naming every Chromium browser uses for its
    /// one big framework (`Google Chrome Framework`, `Brave Browser Framework`, ...).
    nonisolated static func isChromiumFrameworkName(_ name: String) -> Bool {
        name.hasSuffix(" Framework.framework") && name.count > " Framework.framework".count
    }

    /// `/Applications/<known browser>.app/Contents/Frameworks/<Name> Framework.framework/Versions/<version>`
    /// or something inside it. Only the browsers Purge scans: an old version folder
    /// in any other app is not Purge's business.
    nonisolated static func isWhitelistedStaleBrowserFrameworkPath(_ path: String) -> Bool {
        let prefix = "/Applications/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count).split(separator: "/").map(String.init)
        guard parts.count >= 6,
              CacheDiscoveryPaths.chromiumBrowserAppNames.contains(parts[0]),
              parts[1] == "Contents",
              parts[2] == "Frameworks",
              isChromiumFrameworkName(parts[3]),
              parts[4] == "Versions" else { return false }
        return parts[5] != "Current"
    }

    nonisolated static func isMacOSInstallerAppName(_ name: String) -> Bool {
        name.hasPrefix("Install macOS ") && name.hasSuffix(".app")
    }

    /// Apple's full installers all carry a `com.apple.InstallAssistant` bundle ID.
    nonisolated static func isMacOSInstallerBundle(at appURL: URL) -> Bool {
        let plist = appURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        guard let info = NSDictionary(contentsOf: plist),
              let bundleID = info["CFBundleIdentifier"] as? String else { return false }
        return bundleID.hasPrefix("com.apple.InstallAssistant")
    }

    /// `/Applications/Install macOS <Name>.app`, or something inside it, when the
    /// bundle really is an Apple installer.
    nonisolated static func isWhitelistedMacOSInstallerPath(_ path: String) -> Bool {
        let prefix = "/Applications/"
        guard path.hasPrefix(prefix) else { return false }
        guard let appName = path.dropFirst(prefix.count).split(separator: "/").first.map(String.init),
              isMacOSInstallerAppName(appName) else { return false }
        return isMacOSInstallerBundle(at: URL(fileURLWithPath: prefix + appName, isDirectory: true))
    }

    /// One entry directly inside `/System/Volumes/Data/macOS Install Data`, never the
    /// folder itself and never `Locked Files` (#127). This only proves where the path
    /// is. Whether the folder is a leftover is a date rule that changes on disk, so
    /// the scanner, `FileDeleter` and the root helper each check
    /// `MacOSInstallLeftovers.isLeftover` instead of this memoised policy.
    nonisolated static func isWhitelistedMacOSInstallLeftoverPath(_ path: String) -> Bool {
        MacOSInstallLeftovers.isEntryPath(path)
    }

    /// True when this version folder is still in use, or might be, because the
    /// owning browser is running and the loaded version could not be read.
    nonisolated static func staleBrowserFrameworkRefusesDeletion(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        guard isWhitelistedStaleBrowserFrameworkPath(path) else { return false }
        guard let version = frameworkVersion(in: path),
              let appPath = browserAppPath(containing: path) else {
            return true
        }
        let (appIsRunning, loadedVersions) = loadedFrameworkVersions(
            inAppPath: appPath,
            processes: runningProcessPaths()
        )
        return !shouldOfferStaleFrameworkVersion(
            version: version,
            currentVersion: currentFrameworkVersion(in: path),
            loadedVersions: loadedVersions,
            appIsRunning: appIsRunning
        )
    }

    /// Version directory that `Versions/Current` points at. Relative and absolute
    /// symlink targets both reduce to the version folder name.
    nonisolated static func currentFrameworkVersion(in path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.lastIndex(of: "Versions") else { return nil }
        let versionsPath = "/" + parts[0...index].joined(separator: "/")
        let currentLink = versionsPath + "/Current"
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: currentLink) else {
            return nil
        }
        let name = URL(fileURLWithPath: dest, relativeTo: URL(fileURLWithPath: versionsPath, isDirectory: true))
            .lastPathComponent
        guard !name.isEmpty, name != "Current" else { return nil }
        return name
    }

    nonisolated static func runningProcessPaths() -> [RunningProcessPaths] {
        #if canImport(AppKit)
        return NSWorkspace.shared.runningApplications.map { app in
            RunningProcessPaths(
                bundlePath: app.bundleURL?.standardizedFileURL.path,
                executablePath: app.executableURL?.standardizedFileURL.path
            )
        }
        #else
        return []
        #endif
    }

    /// `~/Library/Caches/JetBrains/<IDE><version>/LocalHistory` is the IDE's own
    /// history of every file you edited, kept in the caches folder by JetBrains'
    /// design. Refuse it, and refuse the JetBrains folder and each IDE folder
    /// whole, so the only thing that can go is an IDE folder's other children
    /// (indexes, caches, logs, JCEF data), which the IDE rebuilds.
    nonisolated static let jetBrainsLocalHistoryFolderName = "LocalHistory"

    nonisolated static func isProtectedJetBrainsCachePath(_ path: String, home: String) -> Bool {
        let root = "\(home)/Library/Caches/JetBrains"
        guard PathContainment.isSameOrInside(path, root) else { return false }
        let parts = path.dropFirst(root.count).split(separator: "/").map(String.init)
        // The JetBrains folder itself, or one IDE folder whole.
        if parts.count < 2 { return true }
        return parts[1] == jetBrainsLocalHistoryFolderName
    }

    /// `~/.gem/ruby/<version>/cache` (or a file in it): the downloaded `.gem`
    /// files RubyGems keeps after installing. The gems themselves sit next to it
    /// in `gems/` and are never matched.
    nonisolated static func isWhitelistedGemDownloadCachePath(_ path: String, home: String) -> Bool {
        let root = "\(home)/.gem/ruby/"
        guard path.hasPrefix(root) else { return false }
        let parts = path.dropFirst(root.count).split(separator: "/").map(String.init)
        return parts.count >= 2 && !parts[0].isEmpty && parts[1] == "cache"
    }

    /// `~/Library/Unity`, where Unity keeps its Package Manager cache (up to
    /// 2023.2) and the packages downloaded from the Asset Store.
    nonisolated static let unityFolderRelative = "Library/Unity"

    /// Whether `name` is one of the folders Unity downloads Asset Store packages
    /// into: `Asset Store-5.x`, which every editor since Unity 5 uses, the same
    /// name with another major version, or plain `Asset Store` from Unity 4.
    nonisolated static func isUnityAssetStoreFolderName(_ name: String) -> Bool {
        let prefix = "Asset Store"
        guard name.hasPrefix(prefix) else { return false }
        let rest = name.dropFirst(prefix.count)
        if rest.isEmpty { return true }
        guard rest.hasPrefix("-"), rest.hasSuffix(".x") else { return false }
        let version = rest.dropFirst().dropLast(2)
        return !version.isEmpty && version.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// `~/Library/Unity/Asset Store-5.x` (or a file in it): the `.unitypackage`
    /// files Unity downloaded from the Asset Store (#474). Assets imported from
    /// them stay in their projects. Check First by its explanation, since they
    /// download again only from My Assets with the Unity account. A folder moved
    /// with `ASSETSTORE_CACHE_PATH` or Preferences is never matched.
    nonisolated static func isWhitelistedUnityAssetStorePath(_ path: String, home: String) -> Bool {
        let root = "\(home)/\(unityFolderRelative)/"
        guard path.hasPrefix(root) else { return false }
        guard let first = path.dropFirst(root.count).split(separator: "/", maxSplits: 1).first else { return false }
        return isUnityAssetStoreFolderName(String(first))
    }

    /// One entry directly inside VS Code's or Cursor's `User/workspaceStorage`.
    /// This only proves the shape. Which entries belong to projects that no longer
    /// exist is decided by `EditorWorkspaceStoragePolicy` at scan time, and again
    /// right before the move. The row is Check First, so nothing here is ever
    /// cleaned without the user.
    nonisolated static func isWhitelistedEditorWorkspaceStorageEntry(_ path: String, home: String) -> Bool {
        EditorWorkspaceStoragePolicy.isEntryPath(path, home: home)
    }

    /// Cursor agent leftovers only: a junk temp/empty-window namespace under
    /// `~/.cursor/projects`. Never the `.cursor` root, settings, login, or a
    /// real project folder.
    nonisolated static func isWhitelistedCursorAgentLeftoverPath(_ path: String, home: String) -> Bool {
        CursorAgentLeftoverScanPolicy.isWhitelistedPath(path, home: home)
    }

    /// Whether this path is a build artifact of a real project sitting right above it.
    ///
    /// This is the mechanism that lets Purge offer folders whose *names* are far too
    /// generic to ever allow globally — `bin`, `obj`, `vendor`, `Temp`, and Unity's
    /// `Library`. Nothing is allowed on the strength of its name. The folder only
    /// qualifies when the directory it sits in is demonstrably a project of the matching
    /// kind, proven by a marker file such as `mix.exs`, `composer.json`, or a `.csproj`.
    ///
    /// Deliberately evaluated *after* the never-delete guards in `evaluate`, so a project
    /// checked out inside Pictures, Music, or Mail still exposes nothing.
    /// Whether any rule matching this folder name refuses it because of what is inside.
    ///
    /// Intentionally not memoised: unlike a project marker, the contents this looks for
    /// can appear between one scan and the next. So can a link on the way to a rule
    /// folder that spans more than one name, so that is asked here too, before the
    /// cached verdict in `isOfferedForCleanup` (#564 review).
    nonisolated static func projectArtifactRefusesDeletion(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        guard let candidates = ProjectArtifactCatalog.rulesByFolderName[standardized.lastPathComponent] else {
            return false
        }
        let path = standardized.path
        return candidates.contains { rule in
            if rule.refusesArtifact(at: standardized) { return true }
            let names = rule.folder.split(separator: "/")
            guard names.count > 1, path.hasSuffix("/" + rule.folder) else { return false }
            var root = standardized
            for _ in names { root = root.deletingLastPathComponent() }
            return projectRuleFolderCrossesLink(root: root, folder: rule.folder)
        }
    }

    /// A folder allowed by its name or a project marker can sit under a linked
    /// folder, and the move to the Trash follows the link: `app/android` linked
    /// into `~/Pictures` would trash a `.gradle` in Pictures (#190). The folder
    /// is judged again where it really is. Only a never-delete place refuses it,
    /// so a project on a linked drive still cleans.
    private nonisolated static func resolvesIntoNeverDelete(_ url: URL) -> Bool {
        let resolved = url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).standardizedFileURL
        // A resolved path has no links left, so the second `evaluate` stops here.
        guard resolved.path != url.path else { return false }
        return evaluate(resolved) == .blockedNeverDelete
    }

    /// Whether a folder from just below `base` down to `folder` is a package
    /// on disk, such as a bundle with an extension no name list knows.
    private nonisolated static func crossesPackage(from base: String, to folder: URL) -> Bool {
        var current = base
        for name in folder.standardizedFileURL.path.dropFirst(base.count + 1).split(separator: "/") {
            current += "/" + name
            if (try? URL(fileURLWithPath: current).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true {
                return true
            }
        }
        return false
    }

    /// Whether a folder between a project root and its artifact, for a rule
    /// whose folder spans more than one component, is a link. A linked
    /// `node_modules` in a worktree points at another project's, so
    /// `node_modules/.cache/turbo` or `node_modules/.vite` read through it
    /// would be that project's folder (#564 review). A name with nothing at
    /// it is not a link; a folder that can't be read counts as one.
    nonisolated static func projectRuleFolderCrossesLink(root: URL, folder: String) -> Bool {
        var current = root.standardizedFileURL.path
        for name in folder.split(separator: "/").dropLast() {
            current += "/" + name
            var info = stat()
            if lstat(current, &info) != 0 {
                if errno == ENOENT || errno == ENOTDIR { return false }
                return true
            }
            if (info.st_mode & S_IFMT) == S_IFLNK { return true }
        }
        return false
    }

    /// A project artifact by the catalog's rule, in the home folder or in a folder
    /// the user added for Dev Projects (#318). An added folder counts only while it
    /// is in the list read at the last scan or clean (`ScanFolders.snapshot`; tests
    /// pass `addedRoots`) and only on a disk attached to this Mac. The bare
    /// folder-name rule in `evaluate` stays home only.
    nonisolated static func isWhitelistedProjectArtifactPath(
        _ url: URL,
        home: String,
        addedRoots: [String]? = nil
    ) -> Bool {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        let base: String
        if PathContainment.isSameOrInside(path, home) {
            base = home
        } else if let added = (addedRoots ?? ScanFolders.snapshot).first(where: { PathContainment.isInside(path, $0) }),
                  AppFolders.isOnLocalDisk(standardized) {
            base = added
        } else {
            return false
        }

        guard let candidates = ProjectArtifactCatalog.rulesByFolderName[standardized.lastPathComponent] else {
            return false
        }

        for rule in candidates {
            // Walk back up by however many components the rule's folder spans, so
            // `ios/Pods` anchors on the Xcode project root rather than on `ios`.
            // The path must end in the whole folder: `P/ios/.gradle` is not the
            // `android/.gradle` rule's folder (#190).
            guard path.hasSuffix("/" + rule.folder) else { continue }
            let depth = rule.folder.split(separator: "/").count
            var root = standardized
            for _ in 0..<depth { root = root.deletingLastPathComponent() }
            guard PathContainment.isSameOrInside(root.path, base) else { continue }
            if depth > 1, Self.projectRuleFolderCrossesLink(root: root, folder: rule.folder) { continue }
            // In a folder the user added, never a project inside a `Library`
            // folder, an app or other bundle, a copy of a Mac, a home folder or
            // a backup, or another sync service's folder (#318 review). Unity's
            // own `Library` is the artifact, below the root.
            if base != home {
                let between = root.path.dropFirst(base.count).split(separator: "/")
                if between.contains(where: {
                    $0.caseInsensitiveCompare("Library") == .orderedSame || AppBundleReach.isBundleFolderName($0)
                }) { continue }
                if Self.crossesPackage(from: base, to: root) { continue }
                if ScanFolders.crossesOffLimits(from: base, to: root) { continue }
            }
            guard rule.matchesRoot(root) else { continue }
            // Checked here rather than only in the scanner so that no caller can route
            // around it: a `.terraform` folder holding state is never deletable.
            guard !rule.refusesArtifact(at: standardized) else { continue }
            return true
        }
        return false
    }

    nonisolated static func evaluate(_ url: URL) -> DeletionSafetyDecision {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        let home = cachedHomePath

        if isProtectedSystemCache(standardized)
            || isProtectedAppContainer(standardized)
            || isProtectedLogFolder(standardized) {
            return .blockedNeverDelete
        }

        // ~/Library/Application Support/JetBrains holds installed plugins and all
        // IDE settings, not caches. Refuse it and every descendant up front, before
        // isWhitelistedApplicationSupportCachePath can allow a subfolder that merely
        // ends in "Cache" (e.g. a plugin's own cache dir). ~/Library/Caches/JetBrains
        // is the real, rebuildable cache and is unaffected by this guard.
        let jetBrainsAppSupport = "\(home)/Library/Application Support/JetBrains"
        if PathContainment.isSameOrInside(path, jetBrainsAppSupport) {
            return .blockedNeverDelete
        }
        if isProtectedJetBrainsCachePath(path, home: home) {
            return .blockedNeverDelete
        }

        // ~/Library/Caches/huggingface holds downloaded AI models, not a cache: an
        // app's model weights plus its own index of what it installed (#157).
        // Large Files lists each model there as a row with its own gate, so the
        // cache route refuses the folder and everything in it. The same bytes are
        // never in two tabs, and Clean Safe Items can never take a model.
        if AIModelScanPolicy.isAppModelCachePath(path, home: home) {
            return .blockedNeverDelete
        }

        for allowed in whitelistedPrefixes(home: home) {
            if PathContainment.isSameOrInside(path, allowed) {
                return .allow
            }
        }

        if isWhitelistedApplicationSupportCachePath(path, home: home) {
            return .allow
        }
        if isWhitelistedChromiumUserDataCachePath(path, home: home) {
            return .allow
        }
        if isWhitelistedContainerCachePath(path, home: home) {
            return .allow
        }
        if isWhitelistedTelegramMediaCachePath(path, home: home) {
            return .allow
        }
        if ChatAppScanPolicy.isWhitelistedPath(path, home: home) {
            return .allow
        }
        if isWhitelistedStaleBrowserFrameworkPath(path) {
            return .allow
        }
        if isWhitelistedMacOSInstallerPath(path) {
            return .allow
        }
        if isWhitelistedMacOSInstallLeftoverPath(path) {
            return .allow
        }
        if isWhitelistedOldCLIVersionPath(path, home: home) {
            return .allow
        }
        // Shape only. Whether the version is still in use is checked by
        // `OldToolVersionScanPolicy.refusesDeletion` before every move.
        if OldToolVersionScanPolicy.isWhitelistedPath(path, home: home) {
            return .allow
        }
        // Shape only. Whether a link still names the build is checked by
        // `PlaywrightBuildScanPolicy.refusesDeletion` before every move.
        if PlaywrightBuildScanPolicy.isWhitelistedPath(path, home: home) {
            return .allow
        }
        // Shape only. Whether the cache can rebuild the image, and whether Claude
        // or anything else is using it, is checked by `CoworkVMImageScanPolicy`
        // before every move (#468).
        if CoworkVMImageScanPolicy.isWhitelistedPath(path, home: home) {
            return .allow
        }
        // Shape only: one numbered project folder. Whether it is still a project,
        // and whether VN is closed, is checked by `VNProjectScanPolicy` before
        // every move. Always Check First, since nothing rebuilds it (#591).
        if VNProjectScanPolicy.isProjectPath(path, home: home) {
            return .allow
        }
        // Shape only: a project's session folder, which is emptied session by
        // session and never moved, and one session in it. Never `memory` beside
        // them. Whether the project is gone or unused, and nothing is using it,
        // is checked by `ClaudeCodeSessionScanPolicy` before every move. Always
        // Check First, since nothing rebuilds a conversation (#597).
        if ClaudeCodeSessionScanPolicy.isWhitelistedPath(path, home: home) {
            return .allow
        }
        if gradleLeftover(at: path, home: home) != nil {
            return .allow
        }
        // Shape only. Whether the folder still offers this path is checked by
        // `GoModuleCacheScanPolicy.refusesDeletion` before every move. Its
        // location was checked against both never-delete lists when it was
        // read, and the rule itself refuses the exact paths below (#397).
        if GoModuleCacheScanPolicy.isWhitelistedPath(path) {
            return .allow
        }
        // Shape only, the same way. Whether the folder still holds only
        // Cargo's output, with no build running, is checked by
        // `CargoTargetDirScanPolicy.refusesDeletion` before every move.
        if CargoTargetDirScanPolicy.isWhitelistedPath(path) {
            return .allow
        }
        // Above the never-delete guards on purpose: it is in `/var/folders`, which
        // `/var` refuses.
        if isWhitelistedClangModuleCachePath(path) {
            return .allow
        }
        if isWhitelistedUnfinishedDownloadPath(path, home: home) {
            return .allow
        }
        if isWhitelistedGemDownloadCachePath(path, home: home) {
            return .allow
        }
        if isWhitelistedUnityAssetStorePath(path, home: home) {
            return .allow
        }
        if isWhitelistedEditorWorkspaceStorageEntry(path, home: home) {
            return .allow
        }
        if isWhitelistedCursorAgentLeftoverPath(path, home: home) {
            return .allow
        }
        // Agent worktree leaves under the tools' own home folders (Cursor, Codex,
        // Conductor, T3 Code, Grok Build). Whether one is orphaned is a scan and
        // trash-time check; this only proves the path is that kind of folder.
        if AgentWorktreeScanPolicy.isWhitelistedHomeRootPath(path, home: home) {
            return .allow
        }

        for blocked in neverDeletePrefixes(home: home) {
            if PathContainment.isSameOrInside(path, blocked) {
                return .blockedNeverDelete
            }
        }

        if neverDeleteExactPaths(home: home).contains(path) {
            return .blockedNeverDelete
        }

        let inHome = PathContainment.isSameOrInside(path, home)
        if inHome && whitelistedFolderNames.contains(standardized.lastPathComponent) {
            return resolvesIntoNeverDelete(standardized) ? .blockedNeverDelete : .allow
        }
        // Deliberately below the never-delete guards, exactly like the folder-name rule
        // above it: this matches on a name plus nearby evidence, not on an audited
        // absolute path, so the protections for Pictures, Music, Mail and the rest win.
        if isWhitelistedProjectArtifactPath(standardized, home: home) {
            return resolvesIntoNeverDelete(standardized) ? .blockedNeverDelete : .allow
        }
        // An Xcode build folder outside DerivedData (#480), known by what is in
        // it, not its name. Below the never-delete guards like project artifacts:
        // it can be anywhere in home. Whether a process has it open, or a
        // LaunchAgent starts a program from it, is checked right before the move.
        if XcodeBuildFolderScanPolicy.isWhitelistedPath(path, home: home) {
            return resolvesIntoNeverDelete(standardized) ? .blockedNeverDelete : .allow
        }
        // A linked worktree git still lists (#483). Below the never-delete guards
        // like project artifacts: it can be anywhere in home. Whether it is
        // finished and unused is checked when the list is built and again right
        // before the move, for every listed worktree, offered or not.
        if FinishedWorktreeScanPolicy.isWhitelistedPath(path, home: home) {
            return resolvesIntoNeverDelete(standardized) ? .blockedNeverDelete : .allow
        }
        // Claude Code's `<project>/.claude/worktrees/<name>`. Below the never-delete
        // guards for the same reason as project artifacts: the project can be anywhere.
        if AgentWorktreeScanPolicy.isWhitelistedProjectWorktreePath(path, home: home) {
            return .allow
        }

        return .blockedNotWhitelisted
    }
}
