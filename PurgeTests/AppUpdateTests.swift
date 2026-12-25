import Foundation
import Testing
@testable import Purge

@Suite("AppUpdates")
struct AppUpdateTests {
    @Test("AppVersionComparator compares numeric segments, prefixes, and downgrades")
    func versionComparator() {
        #expect(AppVersionComparator.compare("1.2.3", "1.2.4") == .orderedAscending)
        #expect(AppVersionComparator.compare("v2.0", "2.0.0") == .orderedSame)
        #expect(AppVersionComparator.compare("1.10.0,1234", "1.9.9") == .orderedDescending)
        #expect(AppVersionComparator.isDowngrade(localVersion: "2.1.0", targetVersion: "2.0.5"))
        #expect(!AppVersionComparator.isDowngrade(localVersion: "1.0.0", targetVersion: "latest"))
        #expect(!AppVersionComparator.isDowngrade(localVersion: "1.0.0", targetVersion: "1.0.1"))
    }

    @Test("AppUpdateCLIBridge validates package identifiers safely")
    func validatesPackageIdentifiers() {
        #expect(AppUpdateCLIBridge.isValidIdentifier("google-chrome"))
        #expect(AppUpdateCLIBridge.isValidIdentifier("python@3.13"))
        #expect(AppUpdateCLIBridge.isValidIdentifier("homebrew/cask/raycast"))
        #expect(!AppUpdateCLIBridge.isValidIdentifier(""))
        #expect(!AppUpdateCLIBridge.isValidIdentifier("--force"))
        #expect(!AppUpdateCLIBridge.isValidIdentifier("../evil"))
        #expect(!AppUpdateCLIBridge.isValidIdentifier("foo; rm -rf /"))
        #expect(!AppUpdateCLIBridge.isValidIdentifier("foo bar"))
    }

    @Test("AppUpdateCLIBridge parses brew, mise, and mas outputs")
    func parsesCLIOutputs() throws {
        #expect(AppUpdateCLIBridge.parseBrewVersion("Homebrew 4.5.1\nHomebrew/homebrew-core") == "4.5.1")
        #expect(AppUpdateCLIBridge.parseMiseVersion("2026.1.2 macos-arm64") == "2026.1.2")
        #expect(AppUpdateCLIBridge.stripANSI("\u{1B}[32mhello\u{1B}[0m") == "hello")
        #expect(AppUpdateCLIBridge.detectsPasswordRequirement(stdout: "", stderr: "sudo: a password is required"))
        #expect(AppUpdateCLIBridge.parseUpgradeStage(from: "==> Downloading https://example.com") != nil)
        #expect(AppUpdateCLIBridge.parseBrewUsesOutput("Warning: foo\ngit\nffmpeg\ngit\n") == ["git", "ffmpeg"])

        let outdatedJSON = """
        {
          "formulae": [
            {"name": "ripgrep", "installed_versions": ["14.0.0"], "current_version": "14.1.0", "pinned": false}
          ],
          "casks": [
            {"name": "raycast", "installed_versions": ["1.80.0"], "current_version": "1.81.0"}
          ]
        }
        """
        let outdated = try AppUpdateCLIBridge.parseBrewOutdatedJSON(outdatedJSON)
        #expect(outdated.count == 2)
        #expect(outdated[0].kind == .cask && outdated[0].name == "raycast")
        #expect(outdated[1].kind == .formula && outdated[1].name == "ripgrep")

        let mas = AppUpdateCLIBridge.parseMasOutdatedOutput("497799835 Xcode (16.0 -> 16.1)\n")
        #expect(mas.count == 1)
        #expect(mas[0].appID == "497799835")
        #expect(mas[0].name == "Xcode")

        let miseList = #"{"node":[{"version":"22.0.0","active":true,"installed":true}]}"#
        let miseOutdated = #"{"node":{"current":"22.0.0","latest":"22.1.0","bump":"23.0.0"}}"#
        let miseTools = try AppUpdateCLIBridge.parseMiseTools(listJSON: miseList, outdatedJSON: miseOutdated)
        #expect(miseTools.count == 1)
        #expect(miseTools[0].isOutdated)
        #expect(miseTools[0].latestVersion == "22.1.0")
        #expect(miseTools[0].bumpVersion == "23.0.0")
    }

    @Test("BrewCaskCatalogService parses catalog payloads and matches apps by priority")
    func caskCatalogAndMatching() throws {
        let payload = """
        {
          "casks": {
            "visual-studio-code": {
              "names": ["Visual Studio Code"],
              "version": "1.95.0",
              "tap_string": "homebrew/cask",
              "raw_artifacts": [[":app", ["Visual Studio Code.app"]], [":uninstall", {":quit": "com.microsoft.VSCode"}]]
            },
            "visual-studio-code@insiders": {
              "names": ["Visual Studio Code Insiders"],
              "version": "1.96.0",
              "tap_string": "homebrew/cask",
              "raw_artifacts": [[":app", ["Visual Studio Code - Insiders.app"]]]
            }
          }
        }
        """.data(using: .utf8)!
        let entries = try BrewCaskCatalogService.parseHomebrewPayloadJSON(payload)
        let index = BrewCaskIndex(entries: entries)

        let exact = index.match(appName: "VSCode", bundleFilename: "Other.app", bundleID: "com.microsoft.VSCode")
        #expect(exact?.entry.token == "visual-studio-code")
        #expect(exact?.confidence == .exactBundleID)

        let byFile = index.match(appName: "Code", bundleFilename: "Visual Studio Code.app", bundleID: "unknown")
        #expect(byFile?.entry.token == "visual-studio-code")
        #expect(byFile?.confidence == .exactAppName)
    }

    @Test("AppUpdateStore.buildUnifiedUpdates skips missing-app casks and respects ignored versions")
    func unifiedUpdatesFiltering() {
        let brewOutdated = [
            BrewOutdatedItem(name: "ghost", kind: .cask, installedVersions: ["1.0"], currentVersion: "1.1"),
            BrewOutdatedItem(name: "ignored", kind: .cask, installedVersions: ["2.0"], currentVersion: "2.1"),
            BrewOutdatedItem(name: "fresh", kind: .cask, installedVersions: ["2.0"], currentVersion: "2.2"),
            BrewOutdatedItem(name: "ripgrep", kind: .formula, installedVersions: ["14.0"], currentVersion: "14.1")
        ]
        let brewInstalled = [
            BrewInstalledPackage(name: "ghost", kind: .cask, installedVersion: "1.0", latestVersion: "1.1", outdated: true, appBundleNames: ["Ghost.app"], appPaths: []),
            BrewInstalledPackage(name: "ignored", kind: .cask, installedVersion: "2.0", latestVersion: "2.1", outdated: true, appBundleNames: ["Ignored.app"], appPaths: ["/Applications/Ignored.app"]),
            BrewInstalledPackage(name: "fresh", kind: .cask, installedVersion: "2.0", latestVersion: "2.2", outdated: true, appBundleNames: ["Fresh.app"], appPaths: ["/Applications/Fresh.app"])
        ]
        let result = AppUpdateStore.buildUnifiedUpdates(
            brewOutdated: brewOutdated,
            brewInstalled: brewInstalled,
            miseTools: [],
            catalogIndex: BrewCaskIndex(entries: []),
            includeBump: false,
            ignoredCaskVersions: ["ignored": "2.1", "fresh": "2.1"]
        )
        let ids = Set(result.map(\.id))
        #expect(!ids.contains("cask:ghost"))
        #expect(!ids.contains("cask:ignored"))
        #expect(ids.contains("cask:fresh"))
        #expect(ids.contains("formula:ripgrep"))
    }
}
