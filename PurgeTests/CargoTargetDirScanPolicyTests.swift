import Darwin
import Foundation
import os
import Testing
@testable import Purge

/// The build folder Cargo shares across projects, as one Check First row.
/// Every folder here is a fake one in a temporary home, never the real
/// `~/.cargo` or a real target folder.
@Suite("Cargo shared target folder")
struct CargoTargetDirScanPolicyTests {
    // MARK: Fixtures

    static let tag = """
    Signature: 8a477f597d28d172789f06886806bc55
    # This file is a cache directory tag created by cargo.
    # For information about cache directory tags see https://bford.info/cachedir/

    """

    private static func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-test-cargo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    /// A temporary home with a target folder Cargo could have built at
    /// `relative`: its tag, the rustc cache, two profiles, a cross-compiled
    /// profile, docs, test scratch space and rust-analyzer's own folder.
    private static func makeTarget(at relative: String = "rust-target") throws -> (home: URL, root: URL) {
        let home = try makeHome()
        let root = home.appendingPathComponent(relative, isDirectory: true)
        try lay(root)
        return (home, root)
    }

    private static func lay(_ root: URL) throws {
        try write(root, files: [
            "CACHEDIR.TAG": tag,
            ".rustc_info.json": "{}",
            "debug/.cargo-lock": "",
            "debug/.cargo-build-lock": "",
            "debug/.cargo-artifact-lock": "",
            "debug/deps/libserde.rlib": "x",
            "debug/incremental/foo/s-1/query-cache.bin": "x",
            "release/.cargo-lock": "",
            "release/foo": "x",
            "aarch64-apple-darwin/CACHEDIR.TAG": tag,
            "aarch64-apple-darwin/release/.cargo-lock": "",
            "doc/foo/index.html": "x",
            "rust-analyzer/debug/.cargo-lock": "",
        ])
        try FileManager.default.createDirectory(at: root.appendingPathComponent("tmp"), withIntermediateDirectories: true)
    }

    private static func write(_ root: URL, files: [String: String]) throws {
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    private static func cleanUp(_ home: URL) {
        try? FileManager.default.removeItem(at: home)
    }

    private static func read(_ home: URL, _ environment: [String: String], limited: Bool = false) -> CargoTargetDirScanPolicy.Snapshot? {
        CargoTargetDirScanPolicy.read(environment: environment, home: home, excludedPaths: [], insideHomeOnly: limited)
    }

    private static func env(_ root: URL) -> [String: String] {
        ["CARGO_TARGET_DIR": root.path]
    }

    /// Holds a lock on `path` the way a running Cargo does, until the
    /// returned descriptor is closed.
    private static func holdLock(_ path: URL, _ operation: Int32) throws -> Int32 {
        let descriptor = open(path.path, O_RDONLY)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, operation | LOCK_NB) == 0)
        return descriptor
    }

    private static func names(in folder: URL) -> [String] {
        let walk = FileManager.default.enumerator(atPath: folder.path)
        return (walk?.allObjects as? [String] ?? []).sorted()
    }

    // MARK: Finding the folder

    struct Lookup: Sendable, CustomTestStringConvertible {
        let name: String
        let environment: [String: String]
        /// Cargo's config files that exist, by path, with what they hold.
        let files: [String: String]
        /// The folder Cargo would build into, or nil when Purge finds none.
        let root: String?
        var testDescription: String { name }
    }

    @Test(arguments: [
        Lookup(
            name: "CARGO_TARGET_DIR wins over everything",
            environment: ["CARGO_TARGET_DIR": "/Volumes/Fast/target", "CARGO_BUILD_TARGET_DIR": "/Users/someone/other"],
            files: ["/Users/someone/.cargo/config.toml": "[build]\ntarget-dir = \"/Users/someone/fromfile\"\n"],
            root: "/Volumes/Fast/target"
        ),
        Lookup(
            name: "CARGO_BUILD_TARGET_DIR wins over the config file",
            environment: ["CARGO_BUILD_TARGET_DIR": "/Users/someone/fromenv"],
            files: ["/Users/someone/.cargo/config.toml": "[build]\ntarget-dir = \"/Users/someone/fromfile\"\n"],
            root: "/Users/someone/fromenv"
        ),
        Lookup(
            name: "the config file in Cargo's home",
            environment: [:],
            files: ["/Users/someone/.cargo/config.toml": "[build]\ntarget-dir = \"/Users/someone/fromfile\"\n"],
            root: "/Users/someone/fromfile"
        ),
        Lookup(
            name: "a relative value in the config file is relative to the folder above .cargo",
            environment: [:],
            files: ["/Users/someone/.cargo/config.toml": "[build]\ntarget-dir = \"shared/target\"\n"],
            root: "/Users/someone/shared/target"
        ),
        Lookup(
            name: "CARGO_HOME moves the config file",
            environment: ["CARGO_HOME": "/opt/cargo"],
            files: [
                "/opt/cargo/config.toml": "[build]\ntarget-dir = \"t\"\n",
                "/Users/someone/.cargo/config.toml": "[build]\ntarget-dir = \"/Users/someone/fromfile\"\n",
            ],
            root: "/opt/t"
        ),
        Lookup(
            name: "the legacy config file wins when both exist, as in Cargo",
            environment: [:],
            files: [
                "/Users/someone/.cargo/config": "[build]\ntarget-dir = \"/Users/someone/legacy\"\n",
                "/Users/someone/.cargo/config.toml": "[build]\ntarget-dir = \"/Users/someone/fromfile\"\n",
            ],
            root: "/Users/someone/legacy"
        ),
        // Cargo resolves these against the folder it runs in.
        Lookup(name: "a relative CARGO_TARGET_DIR finds nothing", environment: ["CARGO_TARGET_DIR": "target"], files: [:], root: nil),
        Lookup(name: "a relative CARGO_HOME finds nothing", environment: ["CARGO_HOME": "cargo"],
               files: ["/Users/someone/.cargo/config.toml": "[build]\ntarget-dir = \"/x\"\n"], root: nil),
        Lookup(name: "no setting finds nothing", environment: [:], files: [:], root: nil),
        Lookup(
            name: "a value Purge can't read for sure finds nothing",
            environment: [:],
            files: ["/Users/someone/.cargo/config.toml": "build.target-dir = \"/Users/someone/fromfile\"\n"],
            root: nil
        ),
        Lookup(
            name: "a single dot is tidied as text",
            environment: ["CARGO_TARGET_DIR": "/Users/someone/b/./target"],
            files: [:],
            root: "/Users/someone/b/target"
        ),
        Lookup(
            name: "a parent step finds nothing",
            environment: ["CARGO_TARGET_DIR": "/Users/someone/a/../b/target"],
            files: [:],
            root: nil
        ),
        Lookup(
            name: "a parent step before a combining mark finds nothing",
            environment: ["CARGO_TARGET_DIR": "/Users/someone/a/../\u{0301}target"],
            files: [:],
            root: nil
        ),
        Lookup(
            name: "a CARGO_HOME with a parent step before a combining mark finds nothing",
            environment: ["CARGO_HOME": "/Users/someone/a/../\u{0301}.cargo"],
            files: ["/Users/someone/a/../\u{0301}.cargo/config.toml": "[build]\ntarget-dir = \"/t\"\n"],
            root: nil
        ),
        Lookup(
            name: "a parent step in a config value finds nothing",
            environment: [:],
            files: ["/Users/someone/.cargo/config.toml": "[build]\ntarget-dir = \"../shared\"\n"],
            root: nil
        ),
    ])
    func theFolderIsWhereCargoLooks(lookup: Lookup) {
        let root = CargoTargetDirScanPolicy.configuredRoot(
            environment: lookup.environment,
            home: URL(fileURLWithPath: "/Users/someone"),
            readFile: { lookup.files[$0.path] },
            entry: { lookup.files[$0.path] != nil ? .file : .missing }
        )
        #expect(root?.path == lookup.root)
    }

    struct Config: Sendable, CustomTestStringConvertible {
        let name: String
        let text: String
        let value: CargoTargetDirScanPolicy.ConfigValue
        var testDescription: String { name }
    }

    @Test(arguments: [
        Config(name: "basic string", text: "[build]\ntarget-dir = \"/t\"\n", value: .value("/t")),
        Config(name: "literal string", text: "[build]\ntarget-dir = 'C:\\no\\escapes'\n", value: .value("C:\\no\\escapes")),
        Config(name: "escapes", text: "[build]\ntarget-dir = \"/a\\\\b\\\"c\\u00e9\"\n", value: .value("/a\\b\"cé")),
        Config(name: "comment after", text: "[build] # mine\ntarget-dir = \"/t\" # shared\n", value: .value("/t")),
        Config(name: "quoted key", text: "[build]\n\"target-dir\" = \"/t\"\n", value: .value("/t")),
        Config(name: "spaced header", text: "[ build ]\ntarget-dir=\"/t\"\n", value: .value("/t")),
        Config(name: "other keys and tables", text: """
        [net]
        git-fetch-with-cli = true
        target-dir = "/not-this"

        [build]
        jobs = 8
        rustflags = [
          "-C", "target-cpu=native",
        ]
        target-dir = "/t"

        [build.something]
        target-dir = "/nor-this"

        [alias]
        b = "build"
        """, value: .value("/t")),
        Config(name: "nothing set", text: "[build]\njobs = 4\n", value: .absent),
        Config(name: "empty file", text: "", value: .absent),
        Config(name: "dotted key at the top", text: "build.target-dir = \"/t\"\n", value: .unclear),
        Config(name: "inline table", text: "build = { target-dir = \"/t\" }\n", value: .unclear),
        Config(name: "multi-line string", text: "[build]\ntarget-dir = \"\"\"\n/t\"\"\"\n", value: .unclear),
        Config(name: "include", text: "include = [\"more.toml\"]\n", value: .unclear),
        Config(name: "given twice", text: "[build]\ntarget-dir = \"/a\"\ntarget-dir = \"/b\"\n", value: .unclear),
        Config(name: "a control escape", text: "[build]\ntarget-dir = \"/a\\nb\"\n", value: .unclear),
        Config(name: "LF lines", text: "[build]\ntarget-dir = \"/t\"\n", value: .value("/t")),
        Config(name: "CRLF lines", text: "[build]\r\ntarget-dir = \"/t\"\r\n", value: .value("/t")),
        Config(
            name: "a line separator inside a comment",
            text: "# note\u{2028}[build]\u{2028}target-dir = \"/tmp/other\"\n",
            value: .absent
        ),
        Config(name: "a Unicode NUL", text: "[build]\ntarget-dir = \"/a\\u0000b\"\n", value: .unclear),
        Config(name: "a Unicode newline", text: "[build]\ntarget-dir = \"/a\\u000Ab\"\n", value: .unclear),
        Config(name: "a signed Unicode escape", text: "[build]\ntarget-dir = \"/a\\u+041b\"\n", value: .unclear),
        Config(name: "not a string", text: "[build]\ntarget-dir = 42\n", value: .unclear),
        Config(name: "an empty string", text: "[build]\ntarget-dir = \"\"\n", value: .unclear),
        Config(name: "unclosed string", text: "[build]\ntarget-dir = \"/t\n", value: .unclear),
        Config(name: "trailing junk", text: "[build]\ntarget-dir = \"/t\" x\n", value: .unclear),
        Config(name: "quoted header", text: "[\"build\"]\ntarget-dir = \"/t\"\n", value: .unclear),
        Config(name: "array of build tables", text: "[[build]]\ntarget-dir = \"/t\"\n", value: .unclear),
        Config(name: "dotted target-dir key", text: "[build]\ntarget-dir.x = \"/t\"\n", value: .unclear),
    ])
    func theConfigReaderTakesOnlyWhatItIsSureOf(config: Config) {
        #expect(CargoTargetDirScanPolicy.buildTargetDir(inConfig: config.text) == config.value)
    }

    @Test
    func theConfigFileIsReadFromDisk() throws {
        let (home, root) = try Self.makeTarget(at: "shared/target")
        defer { Self.cleanUp(home) }
        try Self.write(home, files: [".cargo/config.toml": "[build]\ntarget-dir = \"shared/target\"\n"])
        #expect(Self.read(home, [:])?.root == root.path)
    }

    // MARK: Judging the folder

    @Test
    func aRealTargetFolderIsOffered() throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        #expect(Self.read(home, Self.env(root)) == .init(root: root.path, limited: false))
    }

    @Test
    func theLockProbeCreatesNothing() throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        try FileManager.default.removeItem(at: root.appendingPathComponent("release/foo"))
        let before = Self.names(in: home)
        #expect(Self.read(home, Self.env(root)) != nil)
        #expect(Self.names(in: home) == before)
    }

    @Test(arguments: [
        "no tag", "a linked tag", "another signature", "a tag that doesn't name Cargo", "no rustc cache",
        "a rustc cache that is a folder", "no profile",
    ])
    func withoutCargosEvidenceNothingIsOffered(change: String) throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let fm = FileManager.default
        let tag = root.appendingPathComponent("CACHEDIR.TAG")
        let rustc = root.appendingPathComponent(".rustc_info.json")
        switch change {
        case "no tag":
            try fm.removeItem(at: tag)
        case "a linked tag":
            let elsewhere = home.appendingPathComponent("tag")
            try fm.moveItem(at: tag, to: elsewhere)
            try fm.createSymbolicLink(at: tag, withDestinationURL: elsewhere)
        case "another signature":
            try Data("Signature: 0000\n# created by cargo\n".utf8).write(to: tag)
        case "a tag that doesn't name Cargo":
            try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: tag)
        case "no rustc cache":
            try fm.removeItem(at: rustc)
        case "a rustc cache that is a folder":
            try fm.removeItem(at: rustc)
            try fm.createDirectory(at: rustc, withIntermediateDirectories: false)
        default:
            for name in ["debug", "release", "aarch64-apple-darwin"] {
                try fm.removeItem(at: root.appendingPathComponent(name))
            }
        }
        #expect(Self.read(home, Self.env(root)) == nil)
    }

    @Test(arguments: [
        "Cargo.toml", "cargo.lock", ".git/", "src/", "notes.txt", "myproject/", "criterion/",
        "bench/", "aarch64-apple-darwin/notes.txt", "a link",
    ])
    func anythingButCargosOutputAtTheTopRefusesTheFolder(entry: String) throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let fm = FileManager.default
        if entry == "a link" {
            try fm.createSymbolicLink(at: root.appendingPathComponent("debug2"), withDestinationURL: root.appendingPathComponent("debug"))
        } else if entry.hasSuffix("/") {
            // A folder with no `.cargo-lock`, so not a profile.
            try fm.createDirectory(at: root.appendingPathComponent(entry), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: root.appendingPathComponent(entry + "file"))
        } else {
            try Data("x".utf8).write(to: root.appendingPathComponent(entry))
        }
        #expect(Self.read(home, Self.env(root)) == nil)
    }

    @Test
    func customProfilesAndRustAnalyzerFoldersAreCargos() throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        try Self.write(root, files: [
            "release-lto/.cargo-lock": "",
            "wasm32-unknown-unknown/debug/.cargo-lock": "",
            "wasm32-unknown-unknown/doc/index.html": "x",
            "flycheck0/debug/.cargo-lock": "",
            "cargo-timings/cargo-timing.html": "x",
            "package/foo-0.1.0.crate": "x",
            ".future-incompat-report.json": "{}",
            ".rustdoc_fingerprint.json": "{}",
            ".DS_Store": "",
        ])
        #expect(Self.read(home, Self.env(root)) != nil)
    }

    /// Cargo's own folders pass only when they hold what Cargo writes, two
    /// levels down: a user's notes, a checkout or a link there refuses the
    /// whole folder, and so does a bare `flycheck`.
    @Test(arguments: [
        "doc/notes.md", "doc/Cargo.toml", "tmp/myrepo/.git/HEAD", "tmp/link", "package/src/lib.rs",
        "cargo-timings/notes.txt", ".metabuild/notes.txt", "rust-analyzer/notes.txt",
        "rust-analyzer/doc/notes.md", "flycheck/debug/.cargo-lock",
        "aarch64-apple-darwin/doc/notes.md", "debug/saved-project/src/main.rs", "debug/Cargo.toml",
        "debug/deps/.git/HEAD", "aarch64-apple-darwin/release/saved/notes.txt",
        "rust-analyzer/debug/checkout/Cargo.toml",
    ])
    func somethingElseInCargosFoldersRefusesTheFolder(entry: String) throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        if entry == "tmp/link" {
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent(entry), withDestinationURL: home
            )
        } else {
            try Self.write(root, files: [entry: "x"])
        }
        #expect(Self.read(home, Self.env(root)) == nil)
    }

    /// A `doc` folder with a lock file in it is still `doc`, so a file of a
    /// kind rustdoc doesn't write there refuses the folder.
    @Test(arguments: ["doc", "aarch64-apple-darwin/doc", "rust-analyzer/doc"])
    func aDocFolderWithALockFileIsStillChecked(folder: String) throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        try Self.write(root, files: [folder + "/.cargo-lock": "", folder + "/notes.md": "x"])
        #expect(Self.read(home, Self.env(root)) == nil)
    }

    /// What Cargo, rustdoc and rust-analyzer really write there still passes.
    @Test
    func whatCargoWritesInItsFoldersPasses() throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        try Self.write(root, files: [
            "doc/.lock": "",
            "doc/search-index.js": "x",
            "doc/help.html": "x",
            "doc/src/foo/lib.rs.html": "x",
            "doc/static.files/rustdoc.css": "x",
            "package/foo-0.1.0.crate": "x",
            "package/foo-0.1.0/Cargo.toml": "x",
            "package/foo-0.1.0/src/lib.rs": "x",
            "tmp/test-output.txt": "x",
            "cargo-timings/cargo-timing-20261213T100000Z.html": "x",
            ".metabuild/metabuild-foo-1234.rs": "x",
            "rust-analyzer/CACHEDIR.TAG": Self.tag,
            "rust-analyzer/flycheck0/debug/.cargo-lock": "",
            "rust-analyzer/aarch64-apple-darwin/debug/.cargo-lock": "",
            "aarch64-apple-darwin/doc/foo/index.html": "x",
            "debug/build/foo-1234/out/generated.rs": "x",
            "debug/build/foo-1234/output": "x",
            "debug/examples/demo": "x",
            "debug/.fingerprint/foo-1234/lib-foo": "x",
            "debug/deps/foo-1234.dSYM/Contents/Info.plist": "x",
            "debug/foo.d": "x",
        ])
        // Cargo links a binary's debug symbols into the profile folder.
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("debug/foo.dSYM"),
            withDestinationURL: root.appendingPathComponent("debug/deps/foo-1234.dSYM")
        )
        #expect(Self.read(home, Self.env(root))?.root == root.path)
    }

    /// Dev Projects offers a project's own `target`. This row leaves it out,
    /// and lets that folder itself through its guard, so Dev Projects still
    /// can. Everything in it, and every folder that holds it, stays guarded.
    @Test
    func aProjectsOwnTargetIsLeftToDevProjects() throws {
        let (home, root) = try Self.makeTarget(at: "proj/target")
        defer { Self.cleanUp(home) }
        try Self.write(home, files: ["proj/Cargo.toml": "[package]\nname = \"proj\"\n"])
        let state = CargoTargetDirScanPolicy.readState(
            environment: Self.env(root), home: home, excludedPaths: [], insideHomeOnly: false
        )
        #expect(state == .init(configuredRoot: root.path, configuredIsProjectTarget: true))

        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        CargoTargetDirScanPolicy.$testContext.withValue(context) {
            #expect(CargoTargetDirScanPolicy.refreshSnapshot() == nil)
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(root))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root.appendingPathComponent("debug")))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(home.appendingPathComponent("proj")))
        }
    }

    /// Dev Projects offers only a folder named `target`, so a shared folder
    /// with another name beside a manifest is still this row's. A `Cargo.toml`
    /// that is a link or a folder is not a project's manifest here, but the
    /// Rust catalog rule still matches a `target` beside it. So that folder
    /// gets no row of its own and stays guarded, so neither row moves it.
    @Test(arguments: ["a manifest beside another name", "a linked manifest", "a manifest folder"])
    func onlyAProjectsTargetIsLeftToDevProjects(layout: String) throws {
        let relative = layout == "a manifest beside another name" ? "ws/rust-shared" : "ws/target"
        let (home, root) = try Self.makeTarget(at: relative)
        defer { Self.cleanUp(home) }
        let manifest = home.appendingPathComponent("ws/Cargo.toml")
        switch layout {
        case "a manifest beside another name":
            try Data("[workspace]\n".utf8).write(to: manifest)
        case "a linked manifest":
            try Self.write(home, files: ["elsewhere/Cargo.toml": "[workspace]\n"])
            try FileManager.default.createSymbolicLink(
                at: manifest, withDestinationURL: home.appendingPathComponent("elsewhere/Cargo.toml")
            )
        default:
            try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: true)
        }
        #expect(!CargoTargetDirScanPolicy.isProjectTarget(root))
        guard layout != "a manifest beside another name" else {
            #expect(Self.read(home, Self.env(root))?.root == root.path)
            return
        }
        #expect(DeletionSafetyPolicy.isWhitelistedProjectArtifactPath(root, home: home.path))
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        CargoTargetDirScanPolicy.$testContext.withValue(context) {
            #expect(CargoTargetDirScanPolicy.refreshSnapshot() == nil)
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
        }
    }

    /// Cargo hands a `..` step to the kernel, which follows a link before it
    /// steps up. Text alone can't tell where that lands, so such a path
    /// finds nothing, for the folder and for Cargo's home.
    @Test
    func aParentStepInTheConfiguredPathFindsNothing() throws {
        let home = try Self.makeHome()
        defer { Self.cleanUp(home) }
        // Cargo would build in home/rust-target, through the link.
        try Self.lay(home.appendingPathComponent("rust-target"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("real"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("elsewhere"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("elsewhere/link"), withDestinationURL: home.appendingPathComponent("real")
        )
        // Collapsed as text, the path would name this folder instead.
        try Self.lay(home.appendingPathComponent("elsewhere/rust-target"))
        let configured = home.path + "/elsewhere/link/../rust-target"

        let state = CargoTargetDirScanPolicy.readState(
            environment: ["CARGO_TARGET_DIR": configured], home: home, excludedPaths: [], insideHomeOnly: false
        )
        #expect(state.snapshot == nil)
        #expect(state.configuredRoot == nil)
        #expect(CargoTargetDirScanPolicy.configFile(
            environment: ["CARGO_HOME": home.path + "/elsewhere/link/../.cargo"], home: home
        ) == nil)
    }

    @Test
    func aLinkAnywhereOnThePathIsRefused() throws {
        let (home, root) = try Self.makeTarget(at: "real/rust-target")
        defer { Self.cleanUp(home) }
        let fm = FileManager.default
        #expect(Self.read(home, Self.env(root)) != nil)
        // The folder itself is a link.
        let linkedRoot = home.appendingPathComponent("rust-target")
        try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        #expect(Self.read(home, Self.env(linkedRoot)) == nil)
        // A folder above it is a link.
        let linkedParent = home.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: linkedParent, withDestinationURL: home.appendingPathComponent("real"))
        #expect(Self.read(home, Self.env(linkedParent.appendingPathComponent("rust-target"))) == nil)
    }

    @Test
    func homeAndAboveAreRefused() throws {
        let home = try Self.makeHome()
        defer { Self.cleanUp(home) }
        try Self.lay(home)
        #expect(Self.read(home, Self.env(home)) == nil)
        #expect(!CargoTargetDirScanPolicy.acceptsLocation(home.deletingLastPathComponent(), home: home))
        #expect(!CargoTargetDirScanPolicy.acceptsLocation(URL(fileURLWithPath: "/"), home: home))
    }

    @Test(arguments: [
        "Pictures/rust-target", "Library/Mobile Documents/rust-target", "Library/CloudStorage/Dropbox/rust-target",
        "Library/mobile documents/rust-target", "Downloads",
    ])
    func neverDeleteAndICloudFoldersAreRefused(relative: String) throws {
        let (home, root) = try Self.makeTarget(at: relative)
        defer { Self.cleanUp(home) }
        #expect(Self.read(home, Self.env(root)) == nil)
    }

    @Test
    func aFolderAnotherServiceSyncsIsRefused() throws {
        let (home, root) = try Self.makeTarget(at: "Sync/rust-target")
        defer { Self.cleanUp(home) }
        try Data().write(to: home.appendingPathComponent("Sync/.stfolder"))
        #expect(Self.read(home, Self.env(root)) == nil)
    }

    /// A copy of another Mac's home folder inside this one.
    @Test
    func aFolderInsideAHomeCopyIsRefused() throws {
        let (home, root) = try Self.makeTarget(at: "Old Mac/rust-target")
        defer { Self.cleanUp(home) }
        for name in ["Library", "Documents"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent("Old Mac/\(name)"), withIntermediateDirectories: true
            )
        }
        #expect(Self.read(home, Self.env(root)) == nil)
    }

    @Test
    func anExclusionInsideOffersNothing() throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let excluded = root.appendingPathComponent("release").standardizedFileURL.resolvingSymlinksInPath().path
        #expect(CargoTargetDirScanPolicy.read(
            environment: Self.env(root), home: home, excludedPaths: [excluded], insideHomeOnly: false
        ) == nil)
        // The Mac's disk ignores case, so an exclusion saved with other
        // capitals is the same folder.
        for spelling in [excluded.uppercased(), root.path.uppercased() + "/release"] {
            #expect(CargoTargetDirScanPolicy.read(
                environment: Self.env(root), home: home, excludedPaths: [spelling], insideHomeOnly: false
            ) == nil)
        }
    }

    /// Cargo's config file must be a regular file. A FIFO could make the
    /// read wait for ever, so it means no row.
    @Test
    func aConfigFileThatIsNotARegularFileFindsNothing() throws {
        let home = try Self.makeHome()
        defer { Self.cleanUp(home) }
        let cargoHome = home.appendingPathComponent(".cargo", isDirectory: true)
        try FileManager.default.createDirectory(at: cargoHome, withIntermediateDirectories: true)
        try #require(mkfifo(cargoHome.appendingPathComponent("config.toml").path, 0o600) == 0)
        #expect(CargoTargetDirScanPolicy.configFile(environment: [:], home: home) == nil)
        #expect(CargoTargetDirScanPolicy.configuredRoot(environment: [:], home: home) == nil)
    }

    /// A target folder inside a folder another rule offers, such as
    /// `~/Library/Caches`, gets no row: that rule's row is Safe. By spelling
    /// alone, through `evaluate`.
    @Test
    func aFolderInsideAnotherOfferedFolderIsNoticed() {
        // `evaluate` judges by the real home, so these name folders that
        // can't be there: nothing of the user's is read.
        let home = URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
        let name = "purge-test-cargo-\(UUID().uuidString)"
        #expect(CargoTargetDirScanPolicy.isInsideAnotherOfferedFolder(home.appendingPathComponent("Library/Caches/\(name)")))
        #expect(!CargoTargetDirScanPolicy.isInsideAnotherOfferedFolder(home.appendingPathComponent("\(name)/rust-target")))
    }

    /// `evaluate` allows a folder named `target` anywhere in home, with no
    /// project behind it. No row offers it by that name alone, so a shared
    /// folder named `target` still gets this row. Inside `~/Library/Caches`
    /// it still doesn't.
    @Test
    func aSharedFolderNamedTargetIsNotSomeoneElsesRow() {
        let home = URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
        let shared = home.appendingPathComponent("purge-test-shared-\(UUID().uuidString)/target")
        #expect(DeletionSafetyPolicy.evaluate(shared) == .allow)
        #expect(!CargoTargetDirScanPolicy.isInsideAnotherOfferedFolder(shared))
        #expect(CargoTargetDirScanPolicy.isInsideAnotherOfferedFolder(home.appendingPathComponent("Library/Caches/target")))
    }

    /// A shared folder named `target` beside another project's marker, such
    /// as Maven's `pom.xml`, is a Dev Projects row that can be Safe. It gets
    /// no row here, and stays guarded, so neither row moves it.
    @Test
    func aSharedTargetAnotherProjectRuleOffersIsGuarded() throws {
        let (home, root) = try Self.makeTarget(at: "ws/target")
        defer { Self.cleanUp(home) }
        // Without a marker beside it, nothing else offers it.
        #expect(!CargoTargetDirScanPolicy.isInsideAnotherOfferedFolder(root, home: home.path))
        try Data("<project/>".utf8).write(to: home.appendingPathComponent("ws/pom.xml"))
        #expect(DeletionSafetyPolicy.isWhitelistedProjectArtifactPath(root, home: home.path))
        #expect(CargoTargetDirScanPolicy.isInsideAnotherOfferedFolder(root, home: home.path))

        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        CargoTargetDirScanPolicy.$testContext.withValue(context) {
            #expect(CargoTargetDirScanPolicy.refreshSnapshot() == nil)
            #expect(CargoTargetDirScanPolicy.rowPaths().isEmpty)
            // The Maven row's path is refused, so no clean, Safe or not,
            // moves it: `isOfferedForCleanup` asks this first.
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root, reuseRecentRead: true))
        }
    }

    /// A target folder that holds an allowlist entry, such as `~/.cache`
    /// holding Go's build cache, gets no row. By spelling alone.
    @Test
    func aFolderHoldingAnotherOfferedFolderIsNoticed() {
        let home = DeletionSafetyPolicy.cachedHomePath
        #expect(CargoTargetDirScanPolicy.holdsAnotherOfferedFolder(URL(fileURLWithPath: home + "/.cache"), home: home))
        #expect(CargoTargetDirScanPolicy.holdsAnotherOfferedFolder(URL(fileURLWithPath: home + "/.CACHE"), home: home))
        #expect(!CargoTargetDirScanPolicy.holdsAnotherOfferedFolder(URL(fileURLWithPath: home + "/rust-target"), home: home))
    }

    // MARK: A build running now

    /// Newer Cargo holds `.cargo-lock` shared during a build, older Cargo
    /// exclusive, and newer Cargo holds `.cargo-build-lock` exclusive.
    @Test(arguments: [
        ("debug/.cargo-lock", LOCK_SH), ("debug/.cargo-lock", LOCK_EX),
        ("debug/.cargo-build-lock", LOCK_EX), ("aarch64-apple-darwin/release/.cargo-lock", LOCK_SH),
        ("rust-analyzer/debug/.cargo-lock", LOCK_SH),
    ])
    func aHeldLockRefusesTheFolder(lock: String, operation: Int32) throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let descriptor = try Self.holdLock(root.appendingPathComponent(lock), operation)
        #expect(Self.read(home, Self.env(root)) == nil)
        // Closing alone is not enough: another test starting a process at this
        // moment holds a copy of the descriptor, and the lock with it, until
        // that process runs.
        flock(descriptor, LOCK_UN)
        close(descriptor)
        #expect(Self.read(home, Self.env(root)) != nil)
    }

    // MARK: A limited scan

    @Test
    func aLimitedScanSkipsAProtectedFolder() throws {
        let (home, root) = try Self.makeTarget(at: "Documents/rust-target")
        defer { Self.cleanUp(home) }
        #expect(Self.read(home, Self.env(root), limited: true) == nil)
        #expect(Self.read(home, Self.env(root))?.root == root.path)
    }

    @Test
    func aLimitedScanReadsNothingOutsideHome() throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let otherHome = home.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: otherHome, withIntermediateDirectories: true)
        #expect(Self.read(otherHome, Self.env(root), limited: true) == nil)
        #expect(Self.read(home, Self.env(root), limited: true)?.limited == true)
    }

    /// `CARGO_HOME` can name a folder in Documents, and a dotfile link can
    /// lead there. A limited scan opens neither.
    @Test
    func aLimitedScanDoesNotOpenAConfigFileInAProtectedFolder() throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let config = "[build]\ntarget-dir = \"\(root.path)\"\n"
        try Self.write(home, files: ["Documents/cargo/config.toml": config, "Documents/dotfiles/config.toml": config])
        let inDocuments = ["CARGO_HOME": home.appendingPathComponent("Documents/cargo").path]
        #expect(Self.read(home, inDocuments, limited: true) == nil)
        #expect(Self.read(home, inDocuments)?.root == root.path)

        try FileManager.default.createDirectory(at: home.appendingPathComponent(".cargo"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent(".cargo/config.toml"),
            withDestinationURL: home.appendingPathComponent("Documents/dotfiles/config.toml")
        )
        #expect(CargoTargetDirScanPolicy.readState(
            environment: [:], home: home, excludedPaths: [], insideHomeOnly: true
        ).configuredRoot == nil)
        #expect(Self.read(home, [:])?.root == root.path)
    }

    // MARK: Row and gates

    @Test
    func theRowAndTheGateFollowTheSnapshot() throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        try CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot() != nil)
            #expect(CargoTargetDirScanPolicy.rowPaths().map(\.path) == [root.path])
            #expect(DeletionSafetyPolicy.evaluate(root) == .allow)
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(root))
            // Nothing in it on its own, and nothing above it.
            #expect(!CargoTargetDirScanPolicy.isWhitelistedPath(root.path + "/debug"))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root.appendingPathComponent("debug")))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(home))
            // Another spelling is not the row's target.
            #expect(CargoTargetDirScanPolicy.refusesDeletion(URL(fileURLWithPath: root.path.uppercased())))
            // A folder beside it is not this rule's business.
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(home.appendingPathComponent("rust-target-old")))
        }
    }

    /// Even when the row offers nothing, no row moves the configured folder
    /// or a folder that holds it.
    @Test
    func aRefusedFolderIsStillGuarded() throws {
        let (home, root) = try Self.makeTarget(at: "Sync/rust-target")
        defer { Self.cleanUp(home) }
        try Data().write(to: home.appendingPathComponent("Sync/.stfolder"))
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        CargoTargetDirScanPolicy.$testContext.withValue(context) {
            #expect(CargoTargetDirScanPolicy.refreshSnapshot() == nil)
            #expect(CargoTargetDirScanPolicy.rowPaths().isEmpty)
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root.appendingPathComponent("debug")))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(home.appendingPathComponent("Sync")))
            #expect(!CargoTargetDirScanPolicy.isWhitelistedPath(root.path))
        }
    }

    @Test(arguments: ["a file saved at the top", "a build started", "CARGO_TARGET_DIR moved"])
    func aFolderThatChangedAfterTheScanIsRefusedAtTheMove(change: String) throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        var descriptor: Int32 = -1
        defer { if descriptor >= 0 { close(descriptor) } }
        try CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot() != nil)
            switch change {
            case "a file saved at the top":
                try Data("notes".utf8).write(to: root.appendingPathComponent("notes.txt"))
            case "a build started":
                descriptor = try Self.holdLock(root.appendingPathComponent("release/.cargo-lock"), LOCK_SH)
            default:
                let other = home.appendingPathComponent("other-target", isDirectory: true)
                try Self.lay(other)
                context.environment = Self.env(other)
            }
            // The main thread takes the scan's answer; a move reads the disk.
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(root, reuseRecentRead: true))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
        }
    }

    /// The move reads launchd again: a `CARGO_TARGET_DIR` set there after the
    /// scan stops it, and so does a read that fails.
    @Test(arguments: ["moved", "unreadable"])
    func theMoveReadsLaunchdAgain(change: String) throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let other = home.appendingPathComponent("other-target", isDirectory: true)
        try Self.lay(other)
        let answer = OSAllocatedUnfairLock<String?>(initialState: root.path)
        let runner: LaunchdEnvironment.Runner = { _, arguments in
            let value = answer.withLock { $0 }
            guard let value else {
                return ProcessRunner.Output(status: 1, stdout: Data(), stderr: Data(), timedOut: false)
            }
            let text = arguments.last == "CARGO_TARGET_DIR" ? value + "\n" : "\n"
            return ProcessRunner.Output(status: 0, stdout: Data(text.utf8), stderr: Data(), timedOut: false)
        }
        let context = CargoTargetDirScanPolicy.TestContext(home: home, launchdRunner: runner)
        try CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot()?.root == root.path)
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(root))
            answer.withLock { $0 = change == "moved" ? other.path : nil }
            // The main thread takes the scan's answer; a move reads launchd.
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(root, reuseRecentRead: true))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
        }
    }

    @Test
    func theRowIsCheckFirst() {
        let info = DevScanner.automaticSafetyInfo(forDevToolLabel: CargoTargetDirScanPolicy.label, primaryPath: nil)
        #expect(info.level == .medium)
        // From its own entry, not the fallback for a label with none.
        #expect(ExplanationDatabase.record(forKey: CargoTargetDirScanPolicy.explanationKey)?.safetyLevel == .medium)
    }

    // MARK: The clean

    @Test
    func theCleanMovesTheWholeFolder() async throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        let trash = FakeTrash()
        let deleter = FileDeleter(home: home, trash: trash.trash, fullDiskAccessGranted: { true })
        try await CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot() != nil)
            let report = try await deleter.deleteItems(at: [root])
            #expect(report.failedItems.isEmpty)
            #expect(trash.trashedPaths == [root.standardizedFileURL.path])
        }
    }

    @Test
    func theCleanSkipsAFolderWithABuildRunning() async throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        let trash = FakeTrash()
        let deleter = FileDeleter(home: home, trash: trash.trash, fullDiskAccessGranted: { true })
        try await CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot() != nil)
            let descriptor = try Self.holdLock(root.appendingPathComponent("debug/.cargo-build-lock"), LOCK_EX)
            defer { close(descriptor) }
            _ = try await deleter.deleteItems(at: [root])
            _ = await deleter.retryDeleteItem(at: root, displayName: nil, expectedSizeBytes: 0, route: .cache)
            #expect(trash.trashedPaths.isEmpty)
        }
    }

    /// `CARGO_TARGET_DIR` moved after the scan: the old folder stays, through
    /// the clean and through Retry.
    @Test
    func anOldFolderStaysAfterCargoTargetDirMoves() async throws {
        let (home, root) = try Self.makeTarget()
        defer { Self.cleanUp(home) }
        let other = home.appendingPathComponent("other-target", isDirectory: true)
        try Self.lay(other)
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        let trash = FakeTrash()
        let deleter = FileDeleter(home: home, trash: trash.trash, fullDiskAccessGranted: { true })
        try await CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot() != nil)
            context.environment = Self.env(other)
            _ = try await deleter.deleteItems(at: [root])
            _ = await deleter.retryDeleteItem(at: root, displayName: nil, expectedSizeBytes: 0, route: .cache)
        }
        #expect(trash.trashedPaths.isEmpty)
    }

    /// A shared folder named `target`, which `evaluate` also allows by its
    /// name anywhere in home, so only this row's gate stops the old row once
    /// `CARGO_TARGET_DIR` moved. `isOfferedForCleanup`, which Clean and
    /// Retry ask, refuses whatever this gate refuses before any rule
    /// allows it, so the gate's answer is the one to check.
    @Test
    func anOldTargetNamedFolderStaysAfterCargoTargetDirMoves() async throws {
        let (home, root) = try Self.makeTarget(at: "shared/target")
        defer { Self.cleanUp(home) }
        let other = home.appendingPathComponent("other-target", isDirectory: true)
        try Self.lay(other)
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        let trash = FakeTrash()
        let deleter = FileDeleter(home: home, trash: trash.trash, fullDiskAccessGranted: { true })
        try await CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot()?.root == root.path)
            // The row moves while it is Cargo's folder.
            _ = try await deleter.deleteItems(at: [root])
            try #require(trash.trashedPaths == [root.standardizedFileURL.path])

            context.environment = Self.env(other)
            #expect(CargoTargetDirScanPolicy.refreshSnapshot()?.root == other.path)
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root, reuseRecentRead: true))
            _ = try await deleter.deleteItems(at: [root])
            _ = await deleter.retryDeleteItem(at: root, displayName: nil, expectedSizeBytes: 0, route: .cache)
        }
        #expect(trash.trashedPaths == [root.standardizedFileURL.path])
    }

    /// A limited scan reads nothing in a protected folder. A remembered
    /// folder whose parent became a link into Documents is refused without
    /// reading the `Cargo.toml` beside it, even though it would pass.
    @Test
    func aLimitedReadLeavesARememberedFolderBehindALinkUnread() throws {
        let (home, root) = try Self.makeTarget(at: "ws/target")
        defer { Self.cleanUp(home) }
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        try CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot(insideHomeOnly: true)?.root == root.path)
            // Move the project into Documents and link it back, with a
            // manifest that would make it a project's own `target`.
            let documents = home.appendingPathComponent("Documents", isDirectory: true)
            try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
            try FileManager.default.moveItem(
                at: home.appendingPathComponent("ws"), to: documents.appendingPathComponent("ws")
            )
            try FileManager.default.createSymbolicLink(
                at: home.appendingPathComponent("ws"), withDestinationURL: documents.appendingPathComponent("ws")
            )
            try Self.write(documents, files: ["ws/Cargo.toml": "[package]\nname = \"ws\"\n"])

            #expect(CargoTargetDirScanPolicy.refreshSnapshot(insideHomeOnly: true) == nil)
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root, reuseRecentRead: true))
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
        }
    }

    /// A folder this row offered that became a project's own `target`, after
    /// Cargo moved to another folder too. Dev Projects still lists it: the
    /// main thread takes the verdict read for this folder, not for the
    /// folder Cargo uses now. A build holding a lock in it still stops it.
    @Test
    func aRememberedProjectTargetStaysListedAfterCargoMoves() throws {
        let (home, root) = try Self.makeTarget(at: "ws/target")
        defer { Self.cleanUp(home) }
        let other = home.appendingPathComponent("other-target", isDirectory: true)
        try Self.lay(other)
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        try CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot()?.root == root.path)
            try Self.write(home, files: ["ws/Cargo.toml": "[package]\nname = \"ws\"\n"])
            context.environment = Self.env(other)
            try #require(CargoTargetDirScanPolicy.refreshSnapshot()?.root == other.path)
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(root, reuseRecentRead: true))
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(root))

            let descriptor = try Self.holdLock(root.appendingPathComponent("debug/.cargo-build-lock"), LOCK_EX)
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
            CargoTargetDirScanPolicy.refreshSnapshot()
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root, reuseRecentRead: true))
            close(descriptor)
        }
    }

    /// A `Cargo.toml` appeared beside the shared folder after the scan, so it
    /// reads as a project's own `target`. Another project can still build
    /// there through `CARGO_TARGET_DIR`, so it moves only while no build
    /// holds a lock in it.
    @Test
    func aFolderThatBecameAProjectTargetStillWaitsForBuilds() throws {
        let (home, root) = try Self.makeTarget(at: "shared/target")
        defer { Self.cleanUp(home) }
        let context = CargoTargetDirScanPolicy.TestContext(environment: Self.env(root), home: home)
        try CargoTargetDirScanPolicy.$testContext.withValue(context) {
            try #require(CargoTargetDirScanPolicy.refreshSnapshot()?.root == root.path)
            try Self.write(home, files: ["shared/Cargo.toml": "[package]\nname = \"shared\"\n"])
            #expect(CargoTargetDirScanPolicy.refreshSnapshot() == nil)

            let descriptor = try Self.holdLock(root.appendingPathComponent("debug/.cargo-build-lock"), LOCK_EX)
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root))
            close(descriptor)
            #expect(!CargoTargetDirScanPolicy.refusesDeletion(root))
            // Never anything inside it.
            #expect(CargoTargetDirScanPolicy.refusesDeletion(root.appendingPathComponent("debug")))
        }
    }
}

/// Clean Safe Items and scheduled cleans take their list from
/// `manualSafeCleanupCandidates`. The shared target folder is Check First,
/// so it is never on it, while the same row rated Safe would be.
@MainActor
@Suite("Cargo shared target folder: never in a safe clean")
struct CargoTargetDirSafeCleanTests {
    /// The store keeps only rows the policy offers, so the path is an
    /// allowlisted spelling, as in `DevToolWholeToolTests`. It is never
    /// created or read: the fake scan sizes it.
    private func tool(level: SafetyLevel) -> DevTool {
        let path = URL(fileURLWithPath: DeletionSafetyPolicy.cachedHomePath)
            .appendingPathComponent("Library/Caches/purge-test-cargo-\(UUID().uuidString)", isDirectory: true)
        let base = DevScanner.automaticSafetyInfo(forDevToolLabel: CargoTargetDirScanPolicy.label, primaryPath: nil)
        return DevTool(
            definitionKey: CargoTargetDirScanPolicy.explanationKey,
            toolName: CargoTargetDirScanPolicy.label,
            paths: [path],
            sizeBytes: 5_000,
            pathSizeBytesByPath: [path.standardizedFileURL.path: 5_000],
            isDetected: true,
            safetyInfo: SafetyInfo(
                level: level,
                headline: base.headline,
                explanation: base.explanation,
                recoverySteps: base.recoverySteps,
                reinstallCommand: base.reinstallCommand
            )
        )
    }

    private func scanned(_ fake: FakeScans, _ tool: DevTool) async throws -> PurgeStore {
        fake.hasAccess = true
        fake.developerEvents = [
            .devToolFound(tool),
            .devToolSizeResolved(
                id: tool.id,
                pathSizeBytesByPath: tool.pathSizeBytesByPath,
                sizeBytes: tool.sizeBytes,
                lastModified: .distantPast
            ),
        ]
        let store = fake.makeStore()
        await store.scanDeveloper()
        #expect(await eventually {
            store.devTools.count == 1 && tool.standardizedPaths.allSatisfy { store.devToolRepoStatusByPath[$0] != nil }
        })
        return store
    }

    @Test func theCheckFirstRowIsNeverCleanedOrCounted() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let checkFirst = tool(level: DevScanner.automaticSafetyInfo(
            forDevToolLabel: CargoTargetDirScanPolicy.label, primaryPath: nil
        ).level)
        try #require(checkFirst.safetyInfo.level == .medium)
        let store = try await scanned(fake, checkFirst)
        #expect(store.safeCleanupSummary.devToolBytes == 0)
        #expect(store.manualSafeCleanupCandidates().isEmpty)
    }

    /// The control: with every other input the same, a Safe rating would put
    /// it on the list, so the test above fails if the row ever turns Safe.
    @Test func theSameRowRatedSafeWouldBeTaken() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let safe = tool(level: .safe)
        let store = try await scanned(fake, safe)
        #expect(store.safeCleanupSummary.devToolBytes == 5_000)
        #expect(store.manualSafeCleanupCandidates().map { $0.path.standardizedFileURL.path } == safe.standardizedPaths)
    }
}
