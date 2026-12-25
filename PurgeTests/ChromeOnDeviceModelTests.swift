import Foundation
import Testing
@testable import Purge

/// Chrome's Gemini Nano on the AI Models tab (#472). Each channel's
/// `OptGuideOnDeviceModel` folder is one row, offered only while that channel
/// is closed, and the gate admits that folder and nothing else in Chrome's
/// user data folder. Every home here is a throwaway folder, never the real one.
@Suite("Chrome's on-device model is one row per channel, and never the profile around it")
struct ChromeOnDeviceModelTests {
    private typealias Channel = AIModelScanPolicy.ChromeChannel

    private final class Home {
        let url: URL
        init() throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("purge-chrome-model-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: url) }

        @discardableResult
        func file(_ relative: String, bytes: Int = 4096) throws -> URL {
            let target = url.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x5A, count: bytes).write(to: target)
            return target
        }

        /// The layout Chrome's component updater leaves: one version folder
        /// with the weights and a few small files beside them.
        @discardableResult
        func model(_ channel: Channel, weightBytes: Int = 8192) throws -> URL {
            let base = "Library/Application Support/Google/\(channel.folderName)/OptGuideOnDeviceModel/2025.8.8.1141"
            try file("\(base)/weights.bin", bytes: weightBytes)
            try file("\(base)/manifest.json", bytes: 100)
            try file("\(base)/on_device_model_execution_config.pb", bytes: 100)
            try file("\(base)/_metadata/verified_contents.json", bytes: 100)
            return AIModelScanPolicy.chromeModelFolders(channel, home: url)[0]
        }

        /// Chrome 158's manifest broker folder, with the weights one level down.
        @discardableResult
        func manifestModel(_ channel: Channel, weightBytes: Int = 8192) throws -> URL {
            let base = "Library/Application Support/Google/\(channel.folderName)/OptGuideManifestModel"
            try file("\(base)/gemini-nano/weights/weights.bin", bytes: weightBytes)
            try file("\(base)/gemini-nano/manifest.json", bytes: 100)
            return AIModelScanPolicy.chromeModelFolders(channel, home: url)[1]
        }
    }

    private static let nothingRunning: (Channel) -> Bool = { _ in false }
    /// An `lsof -F pcn` listing with nothing in the throwaway home open.
    private static let nothingOpen: OpenFileCheck.Lister = { "p1\ncsomething\nn/usr/lib/dyld\n" }

    private func eligible(
        _ url: URL,
        in home: Home,
        running: @escaping (Channel) -> Bool = nothingRunning,
        openFiles: @escaping OpenFileCheck.Lister = nothingOpen
    ) -> Bool {
        AIModelScanPolicy.isEligibleForDeletion(
            url, home: home.url, environment: [:], isChromeRunning: running, openFiles: openFiles
        )
    }

    @Test("Each channel that downloaded the model is one row for the whole folder")
    func oneRowPerChannel() throws {
        let home = try Home()
        let stable = try home.model(.stable)
        let beta = try home.model(.beta)
        // A profile beside the model is never part of a row.
        try home.file("Library/Application Support/Google/Chrome/Default/History", bytes: 8192)

        let rows = AIModelScanner.chromeModels(home: home.url, isChromeRunning: Self.nothingRunning)
        #expect(rows.count == 2)
        let stableRow = try #require(rows.first { $0.path == stable })
        #expect(stableRow.displayName == "Gemini Nano")
        #expect(stableRow.locationLabel == "Chrome")
        #expect(stableRow.componentPaths == [stable])
        #expect(stableRow.kind == .aiModel(.chromeOnDeviceModel))
        #expect(stableRow.sizeBytes >= 8192 + 3 * 100)
        #expect(stableRow.kind?.explanation.contains("On-device AI") == true)
        let betaRow = try #require(rows.first { $0.path == beta })
        #expect(betaRow.locationLabel == "Chrome Beta")

        // The full scan lists them once, and the sweep adds nothing from Chrome.
        let all = AIModelScanner.allModels(
            home: home.url, environment: [:], access: .full, looseWeightSizeFloor: 4096,
            isChromeRunning: Self.nothingRunning
        )
        #expect(all.filter { $0.kind == .aiModel(.chromeOnDeviceModel) }.count == 2)
        #expect(all.filter { $0.path.path.contains("/Google/") }.count == 2)
    }

    @Test("Chrome 158's manifest folder is part of the channel's one row, and passes the gate on its own")
    func manifestFolderJoinsTheRow() throws {
        let home = try Home()
        let legacy = try home.model(.stable)
        let manifest = try home.manifestModel(.stable)
        let betaManifest = try home.manifestModel(.beta)

        let rows = AIModelScanner.chromeModels(home: home.url, isChromeRunning: Self.nothingRunning)
        #expect(rows.count == 2)
        let stable = try #require(rows.first { $0.locationLabel == "Chrome" })
        #expect(stable.componentPaths == [legacy, manifest])
        #expect(stable.sizeBytes >= 2 * 8192)
        let beta = try #require(rows.first { $0.locationLabel == "Chrome Beta" })
        #expect(beta.path == betaManifest)
        #expect(beta.componentPaths == [betaManifest])

        for component in stable.componentPaths + beta.componentPaths {
            #expect(eligible(component, in: home), "\(component.path)")
        }
        #expect(!eligible(manifest.appendingPathComponent("gemini-nano"), in: home))
        #expect(!eligible(manifest.appendingPathComponent("gemini-nano/weights/weights.bin"), in: home))
    }

    @Test("A limited scan never reads Chrome's folder, which macOS guards as app data")
    func limitedScanLeavesChromeAlone() throws {
        let home = try Home()
        try home.model(.stable)
        try home.manifestModel(.beta)
        #expect(AIModelScanner.chromeModels(home: home.url, access: .limited, isChromeRunning: Self.nothingRunning).isEmpty)
        #expect(AIModelScanner.allModels(
            home: home.url, environment: [:], access: .limited, isChromeRunning: Self.nothingRunning
        ).filter { $0.kind == .aiModel(.chromeOnDeviceModel) }.isEmpty)
    }

    @Test("A channel that is running is not offered, and the others still are")
    func runningChannelIsLeftOut() throws {
        let home = try Home()
        try home.model(.stable)
        let canary = try home.model(.canary)

        let rows = AIModelScanner.chromeModels(home: home.url, isChromeRunning: { $0 == .stable })
        #expect(rows.map(\.path) == [canary])
    }

    @Test("A channel with no model folder, or an empty one, has no row")
    func noModelNoRow() throws {
        let home = try Home()
        try home.file("Library/Application Support/Google/Chrome/Local State", bytes: 100)
        try FileManager.default.createDirectory(
            at: AIModelScanPolicy.chromeModelFolders(.beta, home: home.url)[0], withIntermediateDirectories: true
        )
        #expect(AIModelScanner.chromeModels(home: home.url, isChromeRunning: Self.nothingRunning).isEmpty)
    }

    @Test("The gate takes the model folder while Chrome is closed and nothing has it open")
    func gateAdmitsTheClosedModelFolder() throws {
        let home = try Home()
        let folder = try home.model(.stable)
        #expect(eligible(folder, in: home))
    }

    @Test("The gate refuses the model folder while its channel runs")
    func gateRefusesWhileRunning() throws {
        let home = try Home()
        let stable = try home.model(.stable)
        let beta = try home.model(.beta)
        #expect(!eligible(stable, in: home, running: { $0 == .stable }))
        #expect(eligible(beta, in: home, running: { $0 == .stable }))
    }

    @Test("The gate refuses the model folder while a process has a file in it open, or when lsof can't tell")
    func gateRefusesWhileOpen() throws {
        let home = try Home()
        let folder = try home.model(.stable)
        let weights = folder.appendingPathComponent("2025.8.8.1141/weights.bin").path
        let realWeights = URL(fileURLWithPath: weights).resolvingSymlinksInPath().path
        let open: OpenFileCheck.Lister = { "p42\ncGoogle Chrome Helper\nn\(realWeights)\n" }
        #expect(!eligible(folder, in: home, openFiles: open))
        #expect(!eligible(folder, in: home, openFiles: { nil }))
    }

    @Test("Nothing else in Chrome's user data folder passes, not even files inside the model")
    func gateRefusesEverythingElse() throws {
        let home = try Home()
        let folder = try home.model(.stable)
        let userData = AIModelScanPolicy.chromeUserDataFolder(.stable, home: home.url)
        let profile = try home.file("Library/Application Support/Google/Chrome/Default/History", bytes: 8192)
        let localState = try home.file("Library/Application Support/Google/Chrome/Local State", bytes: 100)
        // A big weight file the loose-weight sweep would take anywhere else.
        let gguf = try home.file("Library/Application Support/Google/Chrome/Default/big.gguf", bytes: 8192)

        for refused in [
            userData,
            userData.appendingPathComponent("Default"),
            profile, localState, gguf,
            folder.appendingPathComponent("2025.8.8.1141"),
            folder.appendingPathComponent("2025.8.8.1141/weights.bin"),
        ] {
            #expect(!eligible(refused, in: home), "\(refused.path)")
        }
        // The Google folder above the channels is not a model either.
        #expect(!eligible(userData.deletingLastPathComponent(), in: home))
    }

    @Test("A model folder that is a link is neither listed nor deletable")
    func linkedModelFolderIsRefused() throws {
        let home = try Home()
        let elsewhere = try home.file("Projects/keep/weights.bin", bytes: 8192).deletingLastPathComponent()
        let folder = AIModelScanPolicy.chromeModelFolders(.stable, home: home.url)[0]
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)

        #expect(AIModelScanner.chromeModels(home: home.url, isChromeRunning: Self.nothingRunning).isEmpty)
        #expect(!eligible(folder, in: home))
    }

    @Test("A link at the Google folder or at a channel folder hides the model from the scan and the gate")
    func linkAboveTheModelIsRefused() throws {
        for linkedPart in ["Library/Application Support/Google", "Library/Application Support/Google/Chrome"] {
            let home = try Home()
            // The real folder the link points at, holding a model of its own.
            let target = home.url.appendingPathComponent("Elsewhere/\(UUID().uuidString)")
            let inside = linkedPart.hasSuffix("/Chrome") ? "" : "/Chrome"
            try home.file("Elsewhere/\(target.lastPathComponent)\(inside)/OptGuideOnDeviceModel/2025.8.8.1141/weights.bin", bytes: 8192)
            let link = home.url.appendingPathComponent(linkedPart)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

            #expect(AIModelScanner.chromeModels(home: home.url, isChromeRunning: Self.nothingRunning).isEmpty, "\(linkedPart)")
            let folder = AIModelScanPolicy.chromeModelFolders(.stable, home: home.url)[0]
            #expect(!eligible(folder, in: home), "\(linkedPart)")
        }
    }

    @Test("The gate asks again after lsof, and refuses if Chrome started meanwhile")
    func gateRefusesWhenChromeStartsDuringTheCheck() throws {
        let home = try Home()
        let folder = try home.model(.stable)
        final class Calls: @unchecked Sendable { var count = 0 }
        let calls = Calls()
        // Closed at the first ask, running by the time lsof returns.
        let startsDuringCheck: (Channel) -> Bool = { _ in
            calls.count += 1
            return calls.count > 1
        }
        #expect(!eligible(folder, in: home, running: startsDuringCheck))
        #expect(calls.count == 2)
    }

    @Test("A row is cleared once a run removed one part and the other is already gone")
    func partlyTrashedRowClearsOnRetry() throws {
        let home = try Home()
        let legacy = try home.model(.stable)
        let manifest = try home.manifestModel(.stable)
        let row = try #require(AIModelScanner.chromeModels(home: home.url, isChromeRunning: Self.nothingRunning).first)
        #expect(row.componentPaths == [legacy, manifest])

        // The first run moved only the legacy folder; the manifest folder failed.
        #expect(!row.isCleared(byDeleting: [legacy.path]))
        // The retry moves the manifest folder and skips the legacy one as missing.
        try FileManager.default.removeItem(at: legacy)
        #expect(row.isCleared(byDeleting: [manifest.path]))
        // A run that removed nothing of this row never clears it.
        #expect(!row.isCleared(byDeleting: []))
    }

    @Test("A Chrome row is never Safe: it lives only on the AI Models tab")
    func rowsAreAIModels() throws {
        let home = try Home()
        try home.model(.dev)
        let row = try #require(AIModelScanner.chromeModels(home: home.url, isChromeRunning: Self.nothingRunning).first)
        #expect(row.category == .aiModel)
        #expect(row.locationLabel == "Chrome Dev")
    }

    @Test(
        "At the delete engine, only the model folder goes to the Trash",
        .enabled(if: !AIModelScanPolicy.ChromeChannel.isRunning(.canary), "Chrome Canary is running")
    )
    func fileDeleterTrashesOnlyTheModelFolder() async throws {
        let home = try Home()
        let folder = try home.model(.canary)
        let profile = try home.file("Library/Application Support/Google/Chrome Canary/Default/History", bytes: 8192)
        let weights = folder.appendingPathComponent("2025.8.8.1141/weights.bin")
        let paths = [folder, weights, profile].map(\.standardizedFileURL)

        let trash = FakeTrash()
        let report = try await FileDeleter(home: home.url, trash: trash.trash).deleteUserSelectedFiles(
            at: paths,
            aiModelPaths: Set(paths.map(\.path))
        )
        #expect(trash.trashedPaths == [folder.standardizedFileURL.path])
        #expect(report.skippedItems.count == 2)
    }

    @Test(
        "A row with both model folders books both folders' sizes at the delete engine",
        .enabled(if: !AIModelScanPolicy.ChromeChannel.isRunning(.canary), "Chrome Canary is running")
    )
    func twoFolderRowBooksItsWholeSize() async throws {
        let home = try Home()
        let legacy = try home.model(.canary, weightBytes: 50_000)
        let manifest = try home.manifestModel(.canary, weightBytes: 70_000)
        let row = try #require(AIModelScanner.chromeModels(home: home.url, isChromeRunning: Self.nothingRunning).first)
        #expect(row.componentPaths == [legacy, manifest])
        #expect(row.componentFolderSizes.count == 2)
        #expect(row.componentFolderSizes.values.reduce(0, +) == row.sizeBytes)

        // What PurgeStore passes for a row with more than one part.
        let trash = FakeTrash()
        let report = try await FileDeleter(home: home.url, trash: trash.trash).deleteUserSelectedFiles(
            at: row.componentPaths,
            pathToExpectedSizeBytes: row.componentFolderSizes,
            aiModelPaths: Set(row.componentPaths.map(\.path))
        )
        #expect(trash.trashedPaths.count == 2)
        #expect(report.bytesMovedToTrash == row.sizeBytes)
        #expect(report.bytesMovedToTrash >= 120_000)
    }
}
