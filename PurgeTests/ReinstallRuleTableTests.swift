import Darwin
import Foundation
import Testing
@testable import Purge

/// The App Caches scan asks for every folder whether it can be brought back, and a
/// missing lockfile keeps a row out of Clean Safe Items. The rules for a folder name
/// come from a table built once. These hold it to the search it replaced, kept below.
@Suite("Rebuild rules by folder name")
struct ReinstallRuleTableTests {
    /// The search the table replaced.
    private static func searchedRules(for name: String) -> [ProjectArtifactRule] {
        ProjectArtifactCatalog.rules.filter {
            URL(fileURLWithPath: $0.folder).lastPathComponent.lowercased() == name
        }
    }

    /// The whole verdict as it was given before the table.
    private static func searchedVerdict(path: URL) -> ReinstallSafetyStatus {
        let rules = searchedRules(for: path.lastPathComponent.lowercased())
        guard !rules.isEmpty else { return .notApplicable }
        let parent = path.deletingLastPathComponent()
        func exists(_ relative: String) -> Bool {
            FileManager.default.fileExists(atPath: parent.appendingPathComponent(relative).standardizedFileURL.path)
        }
        var anyRuleWantedEvidence = false
        for rule in rules {
            guard !rule.rebuildMarkers.isEmpty || !rule.lockfiles.isEmpty else { continue }
            anyRuleWantedEvidence = true
            if !rule.rebuildMarkers.isEmpty, !rule.rebuildMarkers.contains(where: exists) { continue }
            if !rule.lockfiles.isEmpty, !rule.lockfiles.contains(where: exists) { continue }
            return .reinstallable
        }
        return anyRuleWantedEvidence ? .missingLockfile : .notApplicable
    }

    private static let folderNames = Set(ProjectArtifactCatalog.rules.map {
        URL(fileURLWithPath: $0.folder).lastPathComponent
    }).sorted()

    private static let oddNames = [
        "", " ", ".", "..", "/", "~", "com.example.app", "Caches",
        // Whole rule folders, which are paths and not names.
        "ios/Pods", "vendor/bundle", "node_modules/.vite", "target/", "/target",
        "target.", "target ", " target", "target\n", "target\0", ".target", "targets",
        // Accents, precomposed and decomposed.
        "caf\u{E9}", "cafe\u{301}", "target\u{301}", "v\u{E9}ndor", "ve\u{301}ndor", "vendor\u{200D}",
        // Turkish i: capital with a dot, small without one.
        "B\u{130}N", "b\u{131}n", "bi\u{307}n", "L\u{130}BRARY", "L\u{131}brary",
        // The Kelvin sign's lowercase form is a plain k.
        ".stac\u{212A}-work", "\u{FF54}arget",
    ]

    @Test("the table holds the same rules in the same order as a search of the catalog")
    func tableMatchesTheSearch() throws {
        let table = ReinstallSafetyEvaluator.rulesByLowercasedFolderName
        var matched = 0
        for name in Self.folderNames + Self.oddNames {
            for spelling in [name, name.uppercased(), name.lowercased(), name.capitalized] {
                let expected = Self.searchedRules(for: spelling.lowercased())
                #expect(table[spelling.lowercased()] ?? [] == expected, "\(spelling.debugDescription)")
                matched += expected.isEmpty ? 0 : 1

                // The name as the evaluator takes it, off the end of a path.
                let taken = URL(fileURLWithPath: "/tmp/purge-none/\(spelling)").lastPathComponent.lowercased()
                #expect(table[taken] ?? [] == Self.searchedRules(for: taken), "\(spelling.debugDescription)")
            }
        }
        #expect(matched >= Self.folderNames.count * 4)
        // Nothing in the table that the search would not have found, and no rule lost.
        #expect(table.values.map(\.count).reduce(0, +) == ProjectArtifactCatalog.rules.count)
        // `target` is Rust, Maven and sbt twice, in catalog order.
        #expect(table["target"]?.map(\.kind) == [.target, .mavenTarget, .sbtTarget, .sbtTarget])
    }

    @Test("every rule gives the same verdict with no marker, some and all of them")
    func verdictsMatchOnRealFolders() throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-rule-table-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        var seen: Set<ReinstallSafetyStatus> = []

        for (index, rule) in ProjectArtifactCatalog.rules.enumerated() {
            let all = rule.rebuildMarkers + rule.lockfiles
            let sets = [[], rule.rebuildMarkers, rule.lockfiles, all] + all.map { [$0] }
            for (number, markers) in sets.enumerated() {
                // Two folders down, so a marker one level up stays in this project.
                let artifact = container
                    .appendingPathComponent("\(index)-\(number)/outer/project", isDirectory: true)
                    .appendingPathComponent(rule.folder, isDirectory: true)
                try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: true)
                let parent = artifact.deletingLastPathComponent()
                for marker in markers {
                    let file = parent.appendingPathComponent(marker).standardizedFileURL
                    try FileManager.default.createDirectory(
                        at: file.deletingLastPathComponent(), withIntermediateDirectories: true
                    )
                    try Data().write(to: file)
                }
                let name = artifact.lastPathComponent
                for spelling in [name, name.uppercased()] {
                    let path = parent.appendingPathComponent(spelling, isDirectory: true)
                    let verdict = ReinstallSafetyEvaluator.evaluateByFolderNameDeleting(path: path)
                    #expect(verdict == Self.searchedVerdict(path: path), "\(rule.folder) as \(spelling) with \(markers)")
                    seen.insert(verdict)
                }
            }
        }
        #expect(seen == [.notApplicable, .reinstallable, .missingLockfile])
    }

    /// Only the rules are kept between calls. Whether a lockfile is there is not.
    @Test("a lockfile that comes or goes changes the next verdict")
    func markersAreReadFromDiskEachTime() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-rule-table-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let marker = root.appendingPathComponent("Cargo.toml")

        for _ in 0..<2 {
            #expect(ReinstallSafetyEvaluator.evaluateByFolderNameDeleting(path: target) == .missingLockfile)
            try Data().write(to: marker)
            #expect(ReinstallSafetyEvaluator.evaluateByFolderNameDeleting(path: target) == .reinstallable)
            try FileManager.default.removeItem(at: marker)
        }
    }

    /// The search made a file URL from every rule's relative folder, and each one asked
    /// the disk for the current directory. That was a freeze at the end of every App
    /// Caches scan. Counted in system calls, which other tests running at the same time
    /// add to but never take from, so the quietest of many tries is the call's own work.
    @Test("a folder no rule names is looked up without asking the disk per rule")
    func lookupDoesNotAskTheDiskForEachRule() {
        let path = URL(fileURLWithPath: "/tmp/purge-none/com.example.app", isDirectory: true)
        _ = ReinstallSafetyEvaluator.evaluateByFolderNameDeleting(path: path)

        var fewest = Int32.max
        for _ in 0..<2_000 {
            let before = Self.systemCalls()
            _ = ReinstallSafetyEvaluator.evaluateByFolderNameDeleting(path: path)
            let spent = Self.systemCalls() - before
            // A thread that ends in between can make the count drop.
            if spent >= 0 { fewest = min(fewest, spent) }
            if fewest == 0 { break }
        }
        #expect(fewest < ProjectArtifactCatalog.rules.count)
    }

    private static func systemCalls() -> Int32 {
        var info = task_events_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_events_info>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_EVENTS_INFO), $0, &count)
            }
        }
        return info.syscalls_unix
    }

    /// Through a scan: the rows are folders under `~/Library/Caches` that are never
    /// made, so no marker is beside them.
    @MainActor
    @Test("a scan keeps a folder with no lockfile out of Clean Safe Items")
    func aScanKeepsAFolderWithNoLockfileOutOfSafeItems() async throws {
        let scans = FakeScans()
        defer { scans.cleanUp() }
        scans.hasAccess = true
        let folder = "com.purge.test.rule-table-\(UUID().uuidString)"
        let plain = Self.row(folder)
        let unpinned = [Self.row("\(folder)/Pods"), Self.row("\(folder)/NODE_MODULES")]
        for row in [plain] + unpinned {
            try #require(DeletionSafetyPolicy.isOfferedForCleanup(row.path))
        }
        scans.generalEvents = ([plain] + unpinned).flatMap { row -> [CacheScanEvent] in
            [.found(row), .sizeResolved(path: row.path.standardizedFileURL.path, sizeBytes: 1_000_000, lastModified: .distantPast)]
        }
        let store = scans.makeStore()

        await store.scanGeneral()

        let found = Dictionary(uniqueKeysWithValues: store.cacheItems.map { ($0.path.standardizedFileURL.path, $0.reinstallSafety) })
        #expect(found[plain.path.standardizedFileURL.path] == .notApplicable)
        for row in unpinned {
            #expect(found[row.path.standardizedFileURL.path] == .missingLockfile)
        }
        #expect(store.manualSafeCleanupCandidates().map(\.path.standardizedFileURL.path) == [plain.path.standardizedFileURL.path])
    }

    private static func row(_ folder: String) -> CacheItem {
        CacheItem(
            definitionKey: folder,
            location: CacheLocation(
                path: URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
                    .appendingPathComponent("Library/Caches/\(folder)", isDirectory: true),
                sizeBytes: 0,
                lastModified: .distantPast,
                folderName: folder
            ),
            appName: folder,
            safetyInfo: SafetyInfo(level: .safe, headline: folder, explanation: "", recoverySteps: "", reinstallCommand: nil),
            gitStatus: .clean
        )
    }
}
