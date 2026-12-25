import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Eligibility rules gating Universal app slimming before scanning or replacing any bundle.
nonisolated enum AppSlimScanPolicy {
    enum EligibilityResult: Equatable, Sendable {
        case eligible
        case refused(reason: String)
    }

    static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    static let skippedAssetExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "icns", "ico", "car",
        "plist", "strings", "stringsdict", "json", "xml", "yaml", "yml",
        "html", "css", "js", "mjs", "map", "ts", "md", "txt", "pdf",
        "nib", "storyboardc", "ttf", "otf", "woff", "woff2", "mp3", "wav",
        "m4a", "mp4", "mov", "zip", "gz", "pak", "dat", "asar", "db", "sqlite"
    ]

    static func isEligibleBundle(
        _ appURL: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        allowedRoots: [URL]? = nil,
        currentBundleURL: URL? = Bundle.main.bundleURL,
        appleSilicon: Bool = isAppleSilicon,
        requireWritable: Bool = true
    ) -> EligibilityResult {
        guard appleSilicon else {
            return .refused(reason: String(localized: "App Slimming only supports Apple Silicon Macs."))
        }

        let fm = FileManager.default
        let std = appURL.standardizedFileURL
        let path = std.path

        guard std.pathExtension.lowercased() == "app" else {
            return .refused(reason: String(localized: "Only .app bundles can be slimmed."))
        }

        if path.hasPrefix("/System/") || path == "/System" {
            return .refused(reason: String(localized: "Protected system app, skipped."))
        }

        guard let values = try? std.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isSymbolicLink != true,
              values.isDirectory == true
        else {
            return .refused(reason: String(localized: "App bundle is missing or is a symbolic link."))
        }

        let roots = (allowedRoots ?? AppFolders.roots(home: home)).map { $0.standardizedFileURL.path }
        guard roots.contains(where: { PathContainment.isInside(path, $0) }) else {
            return .refused(reason: String(localized: "App is outside the configured app folders."))
        }

        if let currentBundleURL,
           currentBundleURL.standardizedFileURL.path == path {
            return .refused(reason: String(localized: "Purge cannot slim itself."))
        }

        if let bundle = Bundle(url: std),
           let bundleID = bundle.bundleIdentifier?.lowercased() {
            if bundleID.hasPrefix("com.apple.") {
                return .refused(reason: String(localized: "Apple system app, skipped."))
            }
            if let ownID = Bundle.main.bundleIdentifier?.lowercased(), bundleID == ownID {
                return .refused(reason: String(localized: "Purge cannot slim itself."))
            }
        }

        let receiptURL = std.appendingPathComponent("Contents/_MASReceipt/receipt", isDirectory: false)
        if fm.fileExists(atPath: receiptURL.path) {
            return .refused(reason: String(localized: "App Store apps cannot be slimmed."))
        }

        if requireWritable {
            let parentURL = std.deletingLastPathComponent()
            guard fm.isWritableFile(atPath: path), fm.isWritableFile(atPath: parentURL.path) else {
                return .refused(reason: String(localized: "Missing write permission to replace this app."))
            }
        }

        return .eligible
    }

    static func isApplicationRunning(
        at appURL: URL,
        runningBundlePaths: Set<String>? = nil,
        runningBundleIDs: Set<String>? = nil
    ) -> Bool {
        let targetPath = appURL.standardizedFileURL.path
        let targetID = Bundle(url: appURL)?.bundleIdentifier?.lowercased()

        if let runningBundlePaths, runningBundlePaths.contains(targetPath) {
            return true
        }
        if let runningBundleIDs, let targetID, runningBundleIDs.contains(targetID) {
            return true
        }
        if runningBundlePaths != nil || runningBundleIDs != nil {
            return false
        }

        #if canImport(AppKit)
        return NSWorkspace.shared.runningApplications.contains { running in
            guard !running.isTerminated else { return false }
            if let bundleURL = running.bundleURL,
               bundleURL.standardizedFileURL.path == targetPath {
                return true
            }
            if let targetID,
               let runningID = running.bundleIdentifier?.lowercased(),
               runningID == targetID {
                return true
            }
            return false
        }
        #else
        return false
        #endif
    }
}
