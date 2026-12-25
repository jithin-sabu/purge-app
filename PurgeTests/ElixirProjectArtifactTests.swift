import Foundation
import Testing
@testable import Purge

/// Elixir/Erlang projects expose two removable folders: `_build` (compiler output)
/// and `deps` (fetched dependency sources). Neither is allowed by name alone:
/// each is allowed only beside its project file (`mix.exs`; `_build` also beside
/// a `dune-project`). `deps` is a plain English word, and other tools use `_build` too.
private struct MixFixture {
    let root: URL

    init(withMixExs: Bool, withMixLock: Bool = false) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-elixir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if withMixExs {
            try Data().write(to: root.appendingPathComponent("mix.exs"))
        }
        if withMixLock {
            try Data().write(to: root.appendingPathComponent("mix.lock"))
        }
    }

    var buildDir: URL { root.appendingPathComponent("_build", isDirectory: true) }
    var depsDir: URL { root.appendingPathComponent("deps", isDirectory: true) }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite("Elixir artifact safety")
struct ElixirArtifactSafetyTests {

    @Test("_build with no mix.exs beside it is not allowed")
    func buildFolderWithoutMarkerRejected() throws {
        let fixture = try MixFixture(withMixExs: false)
        defer { fixture.cleanUp() }
        #expect(
            !DeletionSafetyPolicy.isWhitelistedProjectArtifactPath(
                fixture.buildDir,
                home: fixture.root.deletingLastPathComponent().path
            )
        )
    }

    /// Both folder-name rules must lose to the never-delete protections, otherwise a
    /// project checked out inside Pictures or Music would expose that folder.
    @Test(arguments: ["Pictures", "Music", "Movies", "Library/Mail"])
    func neverDeletePrefixesBeatFolderNameRules(protectedComponent: String) {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(protectedComponent, isDirectory: true)
            .appendingPathComponent("my_app", isDirectory: true)
        #expect(DeletionSafetyPolicy.evaluate(base.appendingPathComponent("_build")) == .blockedNeverDelete)
        #expect(DeletionSafetyPolicy.evaluate(base.appendingPathComponent("deps")) == .blockedNeverDelete)
    }
}

@Suite("Elixir reinstall safety")
struct ElixirReinstallSafetyTests {

    @Test("deps needs mix.lock so the same versions come back")
    func depsNeedsLockfile() throws {
        let locked = try MixFixture(withMixExs: true, withMixLock: true)
        defer { locked.cleanUp() }
        #expect(
            ReinstallSafetyEvaluator.evaluate(artifactKind: .elixirDeps, artifactURL: locked.depsDir)
                == .reinstallable
        )

        let unlocked = try MixFixture(withMixExs: true, withMixLock: false)
        defer { unlocked.cleanUp() }
        #expect(
            ReinstallSafetyEvaluator.evaluate(artifactKind: .elixirDeps, artifactURL: unlocked.depsDir)
                == .missingLockfile
        )
    }
}

@Suite("Elixir explanations")
struct ElixirExplanationTests {
    @Test(arguments: [DeletableArtifactKind.elixirBuild, .elixirDeps])
    func explanationKeyResolves(kind: DeletableArtifactKind) {
        let record = ExplanationDatabase.matchBundledDatabase(folderName: kind.explanationKey)
        #expect(record != nil, "no explanations.json entry for \(kind.explanationKey)")
    }
}
