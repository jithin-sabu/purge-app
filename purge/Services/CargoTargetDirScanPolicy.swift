import Darwin
import Foundation
import os

/// The build folder Cargo shares across Rust projects, offered whole as one
/// Check First row.
///
/// Dev Projects offers each project's own `target`. A user who sets a shared
/// folder has no `target` in any project, so this row covers that folder
/// instead. It is Check First: every project that builds into it starts its
/// next build from scratch.
///
/// The folder comes from `CARGO_TARGET_DIR`, then `CARGO_BUILD_TARGET_DIR`,
/// then `build.target-dir` in `$CARGO_HOME/config` or `config.toml`, the same
/// order Cargo uses. Each variable is read from Purge's environment and then
/// from launchd. Purge never sees a value set only in a shell profile, so it
/// finds no folder for a user who sets it there. A project's own
/// `.cargo/config.toml` is never read.
///
/// The folder is offered only with Cargo's evidence at its top, nothing else
/// there, and no build running in it. The location rules are the Go module
/// cache's (`GoModuleCacheScanPolicy.acceptsLocation`).
nonisolated enum CargoTargetDirScanPolicy {
    /// The folder Purge last found, when its row offers it.
    struct Snapshot: Equatable, Sendable {
        var root: String
        /// Read by a scan without Full Disk Access, which never looks inside
        /// a protected folder or outside home. A move reads it the same way.
        var limited: Bool
    }

    /// What a refresh keeps: where Cargo builds, by its spelling alone,
    /// whether or not the row may offer it, and the snapshot.
    struct State: Equatable, Sendable {
        var configuredRoot: String?
        /// The configured folder is a project's own `target`, which Dev
        /// Projects offers. `refusesDeletion` lets that folder itself through
        /// and still guards everything in it and every folder that holds it.
        var configuredIsProjectTarget = false
        var snapshot: Snapshot?
    }

    /// The environment and home a test reads from instead of the real ones,
    /// with its own snapshot. The environment can change between a scan and a
    /// clean.
    final class TestContext: @unchecked Sendable {
        let home: URL
        let excludedPaths: Set<String>
        /// Answers `launchctl getenv` for the Cargo names, read at each
        /// refresh and again at the move. Nil reads nothing from launchd.
        let launchdRunner: LaunchdEnvironment.Runner?
        fileprivate let stored = OSAllocatedUnfairLock<State>(initialState: State())
        fileprivate let offered = OSAllocatedUnfairLock<[String: RememberedRoot]>(initialState: [:])
        private let environmentStore: OSAllocatedUnfairLock<[String: String]>

        init(
            environment: [String: String] = [:],
            home: URL,
            excludedPaths: Set<String> = [],
            launchdRunner: LaunchdEnvironment.Runner? = nil
        ) {
            self.environmentStore = OSAllocatedUnfairLock(initialState: environment)
            self.home = home
            self.excludedPaths = excludedPaths
            self.launchdRunner = launchdRunner
        }

        var environment: [String: String] {
            get { environmentStore.withLock { $0 } }
            set { environmentStore.withLock { $0 = newValue } }
        }
    }

    @TaskLocal static var testContext: TestContext?

    /// Set while `readState` asks `evaluate` whether another rule offers a
    /// folder, so the answer leaves this rule out.
    @TaskLocal private static var judgingOtherRules = false

    static let label = "Shared Cargo Target Folder"
    static let explanationKey = "cargo-target-dir"

    /// The first line Cargo writes in `CACHEDIR.TAG`, from the cache directory
    /// tag standard. `cargo clean --target-dir` checks the same line.
    static let cacheDirTagSignature = "Signature: 8a477f597d28d172789f06886806bc55"

    // MARK: Finding the folder

    /// Where Cargo puts its build output for every project, from `environment`
    /// and then Cargo's own config file. Nil when Cargo uses each project's
    /// own `target`, or when Purge can't tell for sure. A relative variable is
    /// relative to the folder Cargo runs in, which Purge doesn't know, so it
    /// finds nothing. Paths are tidied as text only, never by asking the disk,
    /// so a path with a `..` step finds nothing too: Cargo leaves it to the
    /// kernel, which follows a link before it steps up, and the text alone
    /// can't say where that lands. `canRead` says whether a config file may
    /// be opened at all.
    static func configuredRoot(
        environment: [String: String],
        home: URL,
        canRead: (URL) -> Bool = { _ in true },
        readFile: (URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) },
        entry: (URL) -> ConfigEntry = configEntry
    ) -> URL? {
        for name in ["CARGO_TARGET_DIR", "CARGO_BUILD_TARGET_DIR"] {
            if let value = environment[name], !value.isEmpty {
                return absoluteFolder(value)
            }
        }
        guard let file = configFile(environment: environment, home: home, canRead: canRead, entry: entry),
              let text = readFile(file),
              case .value(let value) = buildTargetDir(inConfig: text) else { return nil }
        if value.hasPrefix("/") { return absoluteFolder(value) }
        // Relative to the folder that holds Cargo's home, as Cargo resolves a
        // path from a config file.
        let base = file.deletingLastPathComponent().deletingLastPathComponent().path
        return absoluteFolder(base + "/" + value)
    }

    /// What is at a config file's path, following a link, as Cargo does.
    enum ConfigEntry: Sendable {
        case missing
        case file
        /// A folder, a FIFO or anything else that is not a regular file. A
        /// FIFO could make the read wait for ever.
        case other
    }

    static func configEntry(_ url: URL) -> ConfigEntry {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .missing : .other }
        return (info.st_mode & S_IFMT) == S_IFREG ? .file : .other
    }

    /// The config file Cargo reads from its home: `config` when it is there,
    /// as Cargo prefers the old name when both exist, else `config.toml`. Nil
    /// when `CARGO_HOME` is relative, neither file may be read, or the one
    /// Cargo would read is not a regular file.
    static func configFile(
        environment: [String: String],
        home: URL,
        canRead: (URL) -> Bool = { _ in true },
        entry: (URL) -> ConfigEntry = configEntry
    ) -> URL? {
        let cargoHome: String
        if let value = environment["CARGO_HOME"], !value.isEmpty {
            guard value.hasPrefix("/"), !hasParentStep(value) else { return nil }
            cargoHome = GoModuleCacheScanPolicy.lexicalPath(value)
        } else {
            cargoHome = GoModuleCacheScanPolicy.lexicalPath(home.path + "/.cargo")
        }
        for name in ["config", "config.toml"] {
            let file = URL(fileURLWithPath: cargoHome + "/" + name, isDirectory: false)
            // A limited scan checks before it looks, since the look itself is
            // what could reach a protected folder.
            guard canRead(file) else { return nil }
            switch entry(file) {
            case .missing: continue
            case .file: return file
            case .other: return nil
            }
        }
        return nil
    }

    private static func absoluteFolder(_ value: String) -> URL? {
        guard value.hasPrefix("/"), !hasParentStep(value) else { return nil }
        return URL(fileURLWithPath: GoModuleCacheScanPolicy.lexicalPath(value), isDirectory: true)
    }

    /// Whether a path has a `..` step, read by bytes as the kernel reads it.
    /// A path where a mark combines with a slash counts too: Swift's text
    /// tools take the two as one character, so they would tidy or split the
    /// path somewhere other than the kernel does.
    static func hasParentStep(_ value: String) -> Bool {
        let slash = UInt8(ascii: "/")
        if value.utf8.split(separator: slash).contains(where: { $0.elementsEqual("..".utf8) }) { return true }
        return value.unicodeScalars.lazy.filter { $0 == "/" }.count != value.lazy.filter { $0 == "/" }.count
    }

    // MARK: Reading the config file

    /// What a config file says about `build.target-dir`.
    enum ConfigValue: Equatable, Sendable {
        /// The file doesn't set it.
        case absent
        case value(String)
        /// The file may set it in a form this reader doesn't follow, so
        /// Purge can't tell where Cargo builds.
        case unclear
    }

    private enum Table {
        case root
        case build
        case other
    }

    /// `target-dir` in the `[build]` table, as a basic or literal string on
    /// one line. Not a TOML parser: anything else that could set the value,
    /// such as a dotted `build.target-dir` key, an inline `build` table, a
    /// multi-line string, an `include` of another file or a key given twice,
    /// makes the answer `.unclear`.
    static func buildTargetDir(inConfig text: String) -> ConfigValue {
        // A multi-line string could hold a line that reads like a table
        // header or a key.
        if text.contains("\"\"\"") || text.contains("'''") { return .unclear }
        var table = Table.root
        var found: String?
        // Only LF and CRLF end a line in TOML. Swift takes CRLF as one
        // character, and calls U+2028 and others a newline too, which TOML
        // keeps inside a comment.
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                guard let next = tableAfterHeader(line) else { return .unclear }
                table = next
                continue
            }
            // A line without `=`, such as the rest of an array.
            guard let equals = line.firstIndex(of: "=") else { continue }
            let rawKey = line[..<equals].trimmingCharacters(in: .whitespaces)
            let key = rawKey.filter { $0 != "\"" && $0 != "'" && !$0.isWhitespace }
            switch table {
            case .root:
                if key == "build" || key.hasPrefix("build.") || key == "include" { return .unclear }
            case .build:
                if key.hasPrefix("target-dir.") { return .unclear }
                guard key == "target-dir" else { continue }
                guard ["target-dir", "\"target-dir\"", "'target-dir'"].contains(rawKey), found == nil,
                      let value = singleLineString(line[line.index(after: equals)...]),
                      !value.isEmpty else { return .unclear }
                found = value
            case .other:
                continue
            }
        }
        return found.map { .value($0) } ?? .absent
    }

    /// The table a header line opens, or nil when it can't be read for sure.
    private static func tableAfterHeader(_ line: String) -> Table? {
        let isArray = line.hasPrefix("[[")
        let open = line.index(line.startIndex, offsetBy: isArray ? 2 : 1)
        guard let close = line[open...].firstIndex(of: "]") else { return nil }
        let name = line[open..<close].trimmingCharacters(in: .whitespaces)
        var rest = line[line.index(after: close)...]
        if isArray {
            guard rest.first == "]" else { return nil }
            rest = rest.dropFirst()
        }
        let trailing = rest.trimmingCharacters(in: .whitespaces)
        guard trailing.isEmpty || trailing.hasPrefix("#") else { return nil }
        // A quoted or spaced name could be `build` in another spelling.
        if name.contains("\"") || name.contains("'") { return name.contains("build") ? nil : .other }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if isArray { return parts.first == "build" ? nil : .other }
        return parts == ["build"] ? .build : .other
    }

    /// The string a `= value` part holds, when it is one basic or literal
    /// string followed by nothing but a comment. Nil for anything else,
    /// including an escape other than `\"`, `\\` or a Unicode one: a path with
    /// a control character in it is not one to trust, written out or escaped.
    private static func singleLineString(_ part: Substring) -> String? {
        let value = part.trimmingCharacters(in: .whitespaces)
        guard let quote = value.first, quote == "\"" || quote == "'" else { return nil }
        var result = ""
        var index = value.index(after: value.startIndex)
        var closed = false
        while index < value.endIndex {
            let character = value[index]
            index = value.index(after: index)
            if character == quote {
                closed = true
                break
            }
            if character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) { return nil }
            guard quote == "\"", character == "\\" else {
                result.append(character)
                continue
            }
            guard index < value.endIndex else { return nil }
            let escape = value[index]
            index = value.index(after: index)
            switch escape {
            case "\"", "\\":
                result.append(escape)
            case "u", "U":
                let length = escape == "u" ? 4 : 8
                guard let end = value.index(index, offsetBy: length, limitedBy: value.endIndex),
                      value[index..<end].allSatisfy({ $0.isASCII && $0.isHexDigit }),
                      let number = UInt32(value[index..<end], radix: 16),
                      let scalar = Unicode.Scalar(number),
                      scalar.properties.generalCategory != .control else { return nil }
                result.unicodeScalars.append(scalar)
                index = end
            default:
                return nil
            }
        }
        guard closed else { return nil }
        let trailing = value[index...].trimmingCharacters(in: .whitespaces)
        guard trailing.isEmpty || trailing.hasPrefix("#") else { return nil }
        return result
    }

    // MARK: Judging the folder

    /// Whether `root` is somewhere the row may sit: the Go module cache's
    /// location rules (an allowed spelling, a real local folder reached
    /// through no link, not in iCloud or a folder another sync service
    /// keeps), and no folder on the way that holds a copy of a Mac, a home
    /// folder or a Time Machine backup (`ScanFolders.isOffLimits`).
    static func acceptsLocation(_ root: URL, home: URL) -> Bool {
        guard GoModuleCacheScanPolicy.acceptsLocation(root, home: home) else { return false }
        let homePath = home.standardizedFileURL.path
        // Home itself holds `Library` and `Documents`, so the walk stops below it.
        let boundary = PathContainment.isInside(root.path, homePath) ? homePath : "/"
        var folder = root.standardizedFileURL
        while folder.path != boundary, folder.path != "/" {
            if ScanFolders.isOffLimits(folder) { return false }
            folder.deleteLastPathComponent()
        }
        return true
    }

    /// A project's own `target`: a folder named `target` whose parent holds
    /// a regular `Cargo.toml`. Dev Projects offers it by its own rules, so
    /// this row leaves it alone. Dev Projects offers no other name, so a
    /// shared folder with another name beside a manifest stays this row's.
    static func isProjectTarget(_ root: URL) -> Bool {
        root.lastPathComponent == "target"
            && kind(of: root.deletingLastPathComponent().path + "/Cargo.toml") == .file
    }

    /// Whether a rule other than this one already offers `root` or a folder
    /// above it, such as `~/Library/Caches`. A Safe row there could move the
    /// folder without its Check First, so it gets no row of its own, and
    /// `refusesDeletion` keeps the other row from moving it.
    ///
    /// The folder's own name can be one `evaluate` allows anywhere in home,
    /// such as `target`. No row offers a folder by that name alone: Dev
    /// Projects needs a project's marker beside it. So for the folder itself
    /// what counts is whether any project rule offers it, such as Maven's
    /// `target` beside a `pom.xml`: that row can be Safe, and the gate below
    /// judges the path, not the row. An allowlist entry at the folder is
    /// `holdsAnotherOfferedFolder`'s to find.
    static func isInsideAnotherOfferedFolder(_ root: URL, home: String = DeletionSafetyPolicy.cachedHomePath) -> Bool {
        $judgingOtherRules.withValue(true) {
            var folder = root.standardizedFileURL
            if DeletionSafetyPolicy.whitelistedFolderNames.contains(folder.lastPathComponent) {
                if DeletionSafetyPolicy.isWhitelistedProjectArtifactPath(folder, home: home) { return true }
                folder.deleteLastPathComponent()
            }
            while folder.path != "/" {
                if DeletionSafetyPolicy.evaluate(folder) == .allow { return true }
                folder.deleteLastPathComponent()
            }
            return false
        }
    }

    /// Whether `root` is or holds a folder another row offers: an allowlist
    /// entry, or the Go module cache wherever Go keeps it. Moving `root` would
    /// take that folder without its own row's rules. Compared without case.
    static func holdsAnotherOfferedFolder(_ root: URL, home: String = DeletionSafetyPolicy.cachedHomePath) -> Bool {
        let path = root.standardizedFileURL.path.lowercased()
        let others = DeletionSafetyPolicy.whitelistedPrefixes(home: home) + [GoModuleCacheScanPolicy.configuredRootPath].compactMap { $0 }
        return others.contains { PathContainment.isSameOrInside($0.lowercased(), path) }
    }

    /// Regular files Cargo leaves at the top of its target folder, and
    /// Finder's.
    private static let topFiles: Set<String> = [
        "CACHEDIR.TAG", ".rustc_info.json", ".rustdoc_fingerprint.json", ".future-incompat-report.json", ".DS_Store",
    ]

    /// Folders Cargo makes at the top besides the profile and target-triple
    /// folders: rustdoc's output, `cargo package`'s, test scratch space,
    /// `--timings` reports and generated build scripts.
    private static let cargoFolders: Set<String> = ["doc", "package", "tmp", "cargo-timings", ".metabuild"]

    /// The kinds of file Cargo writes directly in its own folders: rustdoc's
    /// pages and scripts, `cargo package`'s archives, `--timings` reports and
    /// generated build scripts. `tmp` has none, as tests write what they like.
    private static let cargoFolderFileExtensions: [String: Set<String>] = [
        "doc": ["html", "js", "css", "json"],
        "package": ["crate"],
        "cargo-timings": ["html"],
        ".metabuild": ["rs"],
    ]

    /// Files with no extension that sit in those folders: rustdoc's lock and
    /// Finder's file.
    private static let cargoFolderPlainFiles: Set<String> = [".lock", ".DS_Store"]

    /// Names that are never Cargo's at the top, compared without case: a
    /// project's manifest or a checkout means the folder holds the user's work.
    private static let refusedTopNames: Set<String> = ["cargo.toml", "cargo.lock", ".git", "src"]

    /// The lock files Cargo holds in each profile folder while it builds.
    /// `.cargo-lock` is what every Cargo version takes; newer ones also take
    /// `.cargo-build-lock` and `.cargo-artifact-lock`.
    static let lockFileNames = [".cargo-lock", ".cargo-build-lock", ".cargo-artifact-lock"]

    /// The folders whose lock files say whether a build is running, when
    /// everything at `root`'s top is Cargo's. Nil otherwise.
    ///
    /// Evidence: a regular `CACHEDIR.TAG` whose first line is Cargo's
    /// signature and that names Cargo, a regular `.rustc_info.json`, and at
    /// least one profile folder. Every entry at the top must be one Cargo
    /// makes: the files and folders above, a profile folder (any name, as
    /// custom profiles are, holding a regular `.cargo-lock`), a target-triple
    /// folder (a name with a dash, holding only profile folders, `doc` and
    /// the tag), or rust-analyzer's own target folder (`rust-analyzer`,
    /// `flycheck0` and so on). Anything else refuses the folder, even output
    /// of a tool such as criterion, which keeps saved benchmark baselines
    /// there. That is strict on purpose: the folder comes from a variable
    /// that can name any folder, and an unknown entry is the sign that it
    /// holds more than Cargo's output. A link or an exclusion anywhere at the
    /// top refuses it too.
    static func cargoLockFolders(_ root: URL, excludedPaths: Set<String>) -> [String]? {
        let rootPath = root.standardizedFileURL.path
        // Compared without case, as the Mac's disk ignores it: an exclusion
        // saved with other capitals is still inside.
        let spellings = [rootPath.lowercased(), root.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()]
        if excludedPaths.contains(where: { excluded in
            spellings.contains { PathContainment.isSameOrInside(excluded.lowercased(), $0) }
        }) { return nil }
        guard hasCargoTag(rootPath + "/CACHEDIR.TAG"), kind(of: rootPath + "/.rustc_info.json") == .file,
              let names = try? FileManager.default.contentsOfDirectory(atPath: rootPath) else { return nil }
        var lockFolders: [String] = []
        var profiles = 0
        for name in names {
            if refusedTopNames.contains(name.lowercased()) { return nil }
            let path = rootPath + "/" + name
            switch kind(of: path) {
            case .file:
                guard topFiles.contains(name) else { return nil }
            case .folder:
                // Cargo's own folders first: a lock file in `doc` doesn't make
                // it a profile that skips `doc`'s check.
                if cargoFolders.contains(name) {
                    if holdsOtherWork(path, name: name) { return nil }
                } else if isProfileFolder(path) {
                    profiles += 1
                    lockFolders.append(path)
                } else if isRustAnalyzerFolderName(name) {
                    guard let inner = rustAnalyzerLockFolders(path, nested: false) else { return nil }
                    lockFolders += inner
                } else if name.contains("-"), let inTriple = profileFolders(inTriple: path) {
                    profiles += inTriple.count
                    lockFolders += inTriple
                } else {
                    return nil
                }
            case .other, nil:
                return nil
            }
        }
        return profiles > 0 ? lockFolders : nil
    }

    /// `rust-analyzer`, or `flycheck` with at least one digit after it.
    private static func isRustAnalyzerFolderName(_ name: String) -> Bool {
        if name == "rust-analyzer" { return true }
        guard name.hasPrefix("flycheck") else { return false }
        let number = name.dropFirst("flycheck".count)
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Whether one of Cargo's own folders holds something Cargo doesn't put
    /// there, read two levels down: a `.git` or a link anywhere in that
    /// reach, a `Cargo.toml` or `Cargo.lock` directly in it, a `src`
    /// directly in any but `doc` (rustdoc keeps its source pages there), or
    /// a file directly in it of a kind Cargo doesn't write. A folder that
    /// can't be listed counts as holding something.
    private static func holdsOtherWork(_ path: String, name: String) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return true }
        let extensions = cargoFolderFileExtensions[name]
        for child in names {
            let lower = child.lowercased()
            if lower == ".git" || lower == "cargo.toml" || lower == "cargo.lock" { return true }
            if lower == "src", name != "doc" { return true }
            let childPath = path + "/" + child
            switch kind(of: childPath) {
            case .file:
                if let extensions, !cargoFolderPlainFiles.contains(child),
                   !extensions.contains((child as NSString).pathExtension.lowercased()) { return true }
            case .folder:
                guard let inner = try? FileManager.default.contentsOfDirectory(atPath: childPath) else { return true }
                for grandchild in inner {
                    if grandchild.lowercased() == ".git" { return true }
                    if kind(of: childPath + "/" + grandchild) == .other { return true }
                }
            case .other, nil:
                return true
            }
        }
        return false
    }

    /// A folder named like a Cargo profile, holding a regular `.cargo-lock`
    /// and nothing but build output. The lock says Cargo built there, not
    /// that everything there is Cargo's.
    private static func isProfileFolder(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard !name.hasPrefix("."),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return false }
        return kind(of: path + "/.cargo-lock") == .file && holdsOnlyBuildOutput(path)
    }

    /// The folders Cargo makes in a profile folder.
    private static let profileSubfolders: Set<String> = ["deps", "build", "incremental", "examples", ".fingerprint", "native"]

    /// Whether a profile folder holds only what Cargo writes there: files,
    /// the folders above, and debug symbols (`.dSYM`, which Cargo links on
    /// macOS). A `Cargo.toml`, `Cargo.lock`, any other folder or link, or a
    /// `.git` directly in one of Cargo's folders is someone's work, such as
    /// a checkout saved there. Build scripts write what they like further
    /// down, in `build/<crate>/out`, which is left unread.
    private static func holdsOnlyBuildOutput(_ path: String) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
        for child in names {
            let lower = child.lowercased()
            if lower == "cargo.toml" || lower == "cargo.lock" { return false }
            let childPath = path + "/" + child
            switch kind(of: childPath) {
            case .file:
                continue
            case .folder:
                if lower.hasSuffix(".dsym") { continue }
                guard profileSubfolders.contains(child),
                      let inner = try? FileManager.default.contentsOfDirectory(atPath: childPath),
                      !inner.contains(where: { $0.lowercased() == ".git" }) else { return false }
            case .other:
                guard lower.hasSuffix(".dsym") else { return false }
            case nil:
                return false
            }
        }
        return true
    }

    /// The profile folders in a target-triple folder, which holds nothing
    /// else but `doc`, Cargo's tag and Finder's file. Nil when it holds
    /// anything more or no profile folder.
    private static func profileFolders(inTriple path: String) -> [String]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        var profiles: [String] = []
        for name in names {
            let child = path + "/" + name
            switch kind(of: child) {
            case .file:
                guard name == "CACHEDIR.TAG" || name == ".DS_Store" else { return nil }
            case .folder:
                if name == "doc" {
                    if holdsOtherWork(child, name: "doc") { return nil }
                } else if isProfileFolder(child) {
                    profiles.append(child)
                } else {
                    return nil
                }
            case .other, nil:
                return nil
            }
        }
        return profiles.isEmpty ? nil : profiles
    }

    /// rust-analyzer's own target folder is a Cargo target folder too. Its
    /// lock folders, when it holds only what Cargo puts in one: Cargo's top
    /// files, profile folders, target-triple folders, Cargo's own folders
    /// with nothing else in them, and, one level down only, rust-analyzer's
    /// `flycheck<n>` folders. Nil when it holds anything else.
    private static func rustAnalyzerLockFolders(_ path: String, nested: Bool) -> [String]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        var folders: [String] = []
        for name in names {
            if refusedTopNames.contains(name.lowercased()) { return nil }
            let child = path + "/" + name
            switch kind(of: child) {
            case .file:
                guard topFiles.contains(name) else { return nil }
            case .folder:
                if cargoFolders.contains(name) {
                    if holdsOtherWork(child, name: name) { return nil }
                } else if isProfileFolder(child) {
                    folders.append(child)
                } else if !nested, isRustAnalyzerFolderName(name) {
                    guard let inner = rustAnalyzerLockFolders(child, nested: true) else { return nil }
                    folders += inner
                } else if name.contains("-"), let inTriple = profileFolders(inTriple: child) {
                    folders += inTriple
                } else {
                    return nil
                }
            case .other, nil:
                return nil
            }
        }
        return folders
    }

    /// A regular `CACHEDIR.TAG` whose first line is the signature and that
    /// says Cargo made it. Opened without following a link, as the cache
    /// directory tag standard asks.
    static func hasCargoTag(_ path: String) -> Bool {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        var buffer = [UInt8](repeating: 0, count: 1_024)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        guard count > 0, let text = String(bytes: buffer[..<count], encoding: .utf8) else { return false }
        let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let signature = firstLine.hasSuffix("\r") ? firstLine.dropLast() : firstLine
        return signature == cacheDirTagSignature && text.lowercased().contains("cargo")
    }

    /// Whether a Cargo process holds any lock file in `folders`.
    ///
    /// Each lock file that is there is opened read-only, never created, and
    /// asked for an exclusive lock without waiting, which is let go at once.
    /// Exclusive, because newer Cargo holds `.cargo-lock` shared during a
    /// build and its exclusive lock on `.cargo-build-lock`; a shared probe
    /// would miss the first. A file that can't be opened or locked for any
    /// other reason counts as held.
    static func isBuildRunning(in folders: [String]) -> Bool {
        for folder in folders {
            for name in lockFileNames {
                let path = folder + "/" + name
                switch kind(of: path) {
                case nil: continue
                case .folder, .other: return true
                case .file: if isLockHeld(path) { return true }
                }
            }
        }
        return false
    }

    private static func isLockHeld(_ path: String) -> Bool {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return errno != ENOENT }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return true }
        flock(descriptor, LOCK_UN)
        return false
    }

    /// Reads the folder from disk. Nil when Cargo has no shared folder or the
    /// row may not offer it. `insideHomeOnly` is for a scan without Full Disk
    /// Access, which reads nothing outside home and nothing in a protected
    /// folder, such as Documents, before it knows it may.
    static func read(
        environment: [String: String],
        home: URL,
        excludedPaths: Set<String>,
        insideHomeOnly: Bool
    ) -> Snapshot? {
        readState(environment: environment, home: home, excludedPaths: excludedPaths, insideHomeOnly: insideHomeOnly)
            .snapshot
    }

    static func readState(
        environment: [String: String],
        home: URL,
        excludedPaths: Set<String>,
        insideHomeOnly: Bool
    ) -> State {
        let homePath = home.standardizedFileURL.path
        // A limited scan opens Cargo's config only inside home and only where
        // it may read, following a dotfile link only that far: `CARGO_HOME`
        // can name a folder in Documents.
        let realHome = ProtectedLocations.readablePath(of: home, home: home) ?? homePath
        let canRead: (URL) -> Bool = { file in
            guard insideHomeOnly else { return true }
            guard PathContainment.isInside(file.path, homePath),
                  let real = ProtectedLocations.readablePath(of: file, home: home) else { return false }
            return PathContainment.isInside(real, homePath) || PathContainment.isInside(real, realHome)
        }
        guard let root = configuredRoot(environment: environment, home: home, canRead: canRead) else { return State() }
        var state = State(configuredRoot: root.path)
        if insideHomeOnly {
            guard PathContainment.isInside(root.path, homePath),
                  ProtectedLocations.isReadable(root, access: .limited, home: home) else { return state }
        }
        // Not this row's. The folder itself stays Dev Projects' to offer, and
        // `refusesDeletion` still guards what is in it and what holds it.
        if isProjectTarget(root) {
            state.configuredIsProjectTarget = true
            return state
        }
        guard acceptsLocation(root, home: home),
              !isInsideAnotherOfferedFolder(root, home: homePath),
              !holdsAnotherOfferedFolder(root, home: homePath),
              let lockFolders = cargoLockFolders(root, excludedPaths: excludedPaths),
              !isBuildRunning(in: lockFolders) else { return state }
        state.snapshot = Snapshot(root: root.path, limited: insideHomeOnly)
        return state
    }

    // MARK: Snapshot

    /// The folder as last read, for `DeletionSafetyPolicy.evaluate` and the
    /// Dev Tools row list, which never read the disk for it. Refreshed at the
    /// start of each Dev Tools scan and each clean. Nil in the test host until
    /// a test binds `testContext` and refreshes.
    static var snapshot: Snapshot? {
        state.snapshot
    }

    /// Where Cargo builds as last read, even when the row doesn't offer it.
    /// `refusesDeletion` keeps every other row from moving it or a folder
    /// that holds it.
    static var configuredRootPath: String? {
        state.configuredRoot
    }

    private static var state: State {
        if let testContext { return testContext.stored.withLock { $0 } }
        return store.withLock { $0 }
    }

    /// Reads the folder again. Off the main thread: it can run `launchctl`
    /// and lists the folder. The test host never reads the real one.
    /// `readingLaunchd` is false right after another refresh read launchd.
    @discardableResult
    static func refreshSnapshot(insideHomeOnly: Bool = false, readingLaunchd: Bool = true) -> Snapshot? {
        let read: State
        if let testContext {
            read = currentState(insideHomeOnly: insideHomeOnly) ?? State()
            remember(read, limited: insideHomeOnly)
            testContext.stored.withLock { $0 = read }
        } else {
            guard !RemovedAppHandoff.runsInTestHost else { return snapshot }
            if readingLaunchd { LaunchdEnvironment.refresh() }
            read = currentState(insideHomeOnly: insideHomeOnly) ?? State()
            remember(read, limited: insideHomeOnly)
            let changed = store.withLock { stored -> Bool in
                defer { stored = read }
                return stored != read
            }
            if !changed { return read.snapshot }
        }
        // `evaluate` reads the snapshot, so verdicts cached before it changed
        // are stale.
        DeletionSafetyPolicy.clearOfferedForCleanupCache()
        return read.snapshot
    }

    /// The launchd names this row reads.
    static let launchdNames = ["CARGO_TARGET_DIR", "CARGO_BUILD_TARGET_DIR", "CARGO_HOME"]

    /// `readState` with the test's values or the real ones. With
    /// `readingLaunchdNow`, for the check right before a move, the Cargo
    /// names are read from launchd again rather than taken from the start
    /// of the clean, and a read that fails gives nil, so the move is refused.
    private static func currentState(insideHomeOnly: Bool, readingLaunchdNow: Bool = false) -> State? {
        let environment: [String: String]
        let launchd: [String: String]
        if let testContext {
            environment = testContext.environment
            if let runner = testContext.launchdRunner {
                guard let read = launchdValuesNow(runner: runner) else {
                    if readingLaunchdNow { return nil }
                    return readState(
                        environment: environment, home: testContext.home,
                        excludedPaths: testContext.excludedPaths, insideHomeOnly: insideHomeOnly
                    )
                }
                launchd = read
            } else {
                launchd = [:]
            }
        } else {
            environment = ProcessInfo.processInfo.environment
            if readingLaunchdNow {
                guard let read = launchdValuesNow(runner: nil) else { return nil }
                launchd = read
            } else {
                launchd = LaunchdEnvironment.values
            }
        }
        return readState(
            environment: LaunchdEnvironment.merged(into: environment, launchd: launchd),
            home: testContext?.home ?? FileManager.default.homeDirectoryForCurrentUser,
            excludedPaths: testContext?.excludedPaths ?? ExcludedPathsStore.allExcludedPaths(),
            insideHomeOnly: insideHomeOnly
        )
    }

    /// The Cargo names read from launchd now. Nil when a read fails.
    private static func launchdValuesNow(runner: LaunchdEnvironment.Runner?) -> [String: String]? {
        var values: [String: String] = [:]
        for name in launchdNames {
            switch LaunchdEnvironment.readNow(name, runner: runner) {
            case .value(let value): values[name] = value
            case .unset: continue
            case .failed: return nil
            }
        }
        return values
    }

    private static let store = OSAllocatedUnfairLock<State>(initialState: State())

    /// A folder this row has offered, and whether, at the last read off the
    /// main thread, it may move as a project's own `target`.
    struct RememberedRoot: Equatable, Sendable {
        let path: String
        var mayMoveAsProjectTarget: Bool
        /// The access of the last read: a limited one reads nothing outside
        /// home and nothing in a protected folder.
        var limited: Bool
    }

    /// Every folder this row has offered since launch, keyed lowercased. A
    /// row from an earlier scan can still be picked, and Retried, after
    /// Cargo moved on, so `refusesDeletion` keeps these under this row's
    /// gate.
    private static let offeredStore = OSAllocatedUnfairLock<[String: RememberedRoot]>(initialState: [:])

    private static var offeredRoots: [String: RememberedRoot] {
        if let testContext { return testContext.offered.withLock { $0 } }
        return offeredStore.withLock { $0 }
    }

    private static func updateOffered(_ change: (inout [String: RememberedRoot]) -> Void) {
        if let testContext {
            testContext.offered.withLock { change(&$0) }
        } else {
            offeredStore.withLock { change(&$0) }
        }
    }

    /// Adds the folder just offered and reads each older one again, off the
    /// main thread, so the main thread can take that answer. With the
    /// refresh's access: a limited one leaves a folder it may not read
    /// unread and refused.
    private static func remember(_ read: State, limited: Bool) {
        let current = read.snapshot?.root
        var verdicts: [String: Bool] = [:]
        for (key, entry) in offeredRoots where entry.path != current {
            verdicts[key] = staleRootMayMove(entry.path, limited: limited)
        }
        updateOffered { roots in
            for (key, mayMove) in verdicts {
                roots[key]?.mayMoveAsProjectTarget = mayMove
                roots[key]?.limited = limited
            }
            if let current {
                roots[current.lowercased()] = RememberedRoot(path: current, mayMoveAsProjectTarget: false, limited: limited)
            }
        }
    }

    // MARK: Row and gates

    /// The folder the row offers, if any.
    static func rowPaths() -> [URL] {
        guard let snapshot else { return [] }
        return [URL(fileURLWithPath: snapshot.root, isDirectory: true)]
    }

    /// Shape only, for `evaluate`: the folder itself as last read, never
    /// anything in it or above it, and never one of the exact folders
    /// `evaluate` refuses, whatever was read.
    static func isWhitelistedPath(_ path: String, home: String = DeletionSafetyPolicy.cachedHomePath) -> Bool {
        guard !judgingOtherRules, let snapshot, path == snapshot.root else { return false }
        return !DeletionSafetyPolicy.neverDeleteExactPaths(home: home).contains { $0.lowercased() == path.lowercased() }
    }

    /// Whether `url` is the shared folder as last read.
    static func isTargetRoot(_ url: URL) -> Bool {
        guard let snapshot else { return false }
        return url.standardizedFileURL.path == snapshot.root
    }

    /// Checked before every move. Paths are compared without case, since the
    /// Mac's disk ignores it.
    /// - A folder that holds the configured folder is never moved whole, by
    ///   any row, so a Safe row can't take it without its Check First.
    ///   Folders emptied entry by entry are judged by their entries.
    /// - Nothing inside the folder moves on its own, by any row.
    /// - The folder itself moves only as this row's target, spelled exactly
    ///   as the scan found it, and only while the folder, read again from
    ///   disk with the scan's access and launchd's values read again, still
    ///   passes every check. So a file saved at its top since the scan, a
    ///   build that started, `CARGO_TARGET_DIR` moved elsewhere or a launchd
    ///   read that fails stops the move.
    /// - A project's own `target` named as the configured folder is Dev
    ///   Projects' to move, by its own gates; this lets the folder itself
    ///   through and nothing else.
    /// - A folder this row offered that is no longer its target stays under
    ///   this gate: see `refusesStaleRoot`.
    /// The Dev Tools filter asks on the main thread on every scan flush and
    /// takes the scan's answer for the last part.
    static func refusesDeletion(_ url: URL, reuseRecentRead: Bool = false) -> Bool {
        let current = Self.state
        let path = url.standardizedFileURL.path
        let offered = offeredRoots
        if !offered.isEmpty, path != current.snapshot?.root, let entry = offered[path.lowercased()] {
            return refusesStaleRoot(path, remembered: entry, reuseRecentRead: reuseRecentRead)
        }
        guard let configured = current.configuredRoot else { return false }
        let holdsRoot = isSameOrInsideIgnoringCase(configured, path)
        let insideRoot = isSameOrInsideIgnoringCase(path, configured)
        guard holdsRoot || insideRoot else { return false }
        if !insideRoot {
            return !DeletionSafetyPolicy.shouldDeleteContentsOnly(url)
        }
        if current.configuredIsProjectTarget, path == configured { return false }
        guard let snapshot = current.snapshot, path == snapshot.root else { return true }
        if reuseRecentRead { return false }
        guard let fresh = currentState(insideHomeOnly: snapshot.limited, readingLaunchdNow: true) else { return true }
        return fresh.snapshot != snapshot
    }

    /// A folder this row offered that is no longer its target, because Cargo
    /// builds elsewhere now or a `Cargo.toml` appeared beside it. Another
    /// rule can still allow it by its name alone, such as `target` anywhere
    /// in home, so a pick of the old row, or a Retry, would move it without
    /// this row's checks. It moves only as a project's own `target`, by Dev
    /// Projects' gates, and only while no Cargo build holds a lock in it,
    /// since another project can still build there through its own
    /// `CARGO_TARGET_DIR`. The main thread takes the answer of the last
    /// read off it, kept for each folder, whatever Cargo is set to now; a
    /// move reads the folder again.
    private static func refusesStaleRoot(_ path: String, remembered: RememberedRoot, reuseRecentRead: Bool) -> Bool {
        // Only the spelling the row offered; another one is refused.
        guard path == remembered.path else { return true }
        if reuseRecentRead { return !remembered.mayMoveAsProjectTarget }
        let mayMove = staleRootMayMove(path, limited: remembered.limited)
        updateOffered { $0[path.lowercased()]?.mayMoveAsProjectTarget = mayMove }
        return !mayMove
    }

    /// Whether a folder this row offered may move now as a project's own
    /// `target`: it is one, still holds only Cargo's output, and no Cargo
    /// build holds a lock in it. With `limited` access, a folder outside
    /// home or behind a link into a protected folder is refused before
    /// anything in or beside it is read, as `readState` does for the
    /// configured folder.
    private static func staleRootMayMove(_ path: String, limited: Bool) -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if limited {
            let home = testContext?.home ?? FileManager.default.homeDirectoryForCurrentUser
            guard PathContainment.isInside(path, home.standardizedFileURL.path),
                  ProtectedLocations.isReadable(url, access: .limited, home: home) else { return false }
        }
        guard isProjectTarget(url) else { return false }
        let excluded = testContext?.excludedPaths ?? ExcludedPathsStore.allExcludedPaths()
        guard let folders = cargoLockFolders(url, excludedPaths: excluded) else { return false }
        return !isBuildRunning(in: folders)
    }

    /// `path` is `root` or below it, ignoring case. Anchored, so most calls
    /// stop at the first character that differs; this runs for every scanned
    /// item.
    private static func isSameOrInsideIgnoringCase(_ path: String, _ root: String) -> Bool {
        guard let match = path.range(of: root, options: [.caseInsensitive, .anchored]) else { return false }
        return match.upperBound == path.endIndex || path[match.upperBound] == "/"
    }

    // MARK: Helpers

    private enum Kind {
        case file
        case folder
        /// A link, or anything else that is neither a regular file nor a
        /// folder.
        case other
    }

    /// What is at `path`, never following a link. Nil when nothing is.
    private static func kind(of path: String) -> Kind? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .folder
        default: return .other
        }
    }
}
