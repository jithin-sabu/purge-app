import Foundation

/// Finds the programs `go install` put in Go's bin folder, and is the delete
/// gate for them (#578).
///
/// Go has no uninstall command: a tool it installed is one program file, and
/// removing the tool means moving that file to the Trash. So this is a gate of
/// Purge's own, not a package manager's command, and it only ever names a
/// file directly in the bin folder.
///
/// The folder is found the way Go finds it: `GOBIN`, else the first `GOPATH`
/// entry plus `bin`, else `~/go/bin`, each read from Purge's environment,
/// then launchd, then Go's env file. Purge can't see a value set only in a
/// shell profile. The folder must be inside the home folder, outside every
/// folder macOS protects, and pass the Go module cache's location rules
/// (`GoModuleCacheScanPolicy.acceptsLocation`).
///
/// A file counts only with Go's own evidence. `go version -m` must say it was
/// built from a module at a released version with a checksum, which is what
/// `go install path@version` leaves and what fetches it again. A program
/// built from a checkout says `(devel)` and has no checksum, so the user's
/// own builds are never offered. Without a Go program to ask, nothing is.
///
/// Nothing here reaches `DeletionSafetyPolicy.evaluate`. The gate reads the
/// folder and asks Go again at delete time.
nonisolated enum GoInstalledToolScanPolicy {
    /// What `go version -m` says a program was built from.
    nonisolated struct Module: Equatable, Sendable {
        /// The package of the program, such as `golang.org/x/tools/gopls`.
        let package: String
        let version: String
    }

    /// Which file a row stood for at the scan: device, file number, size and
    /// modified time. The removal moves the file only while it still matches,
    /// so a program installed over it after the sheet opened is left alone.
    nonisolated struct Stamp: Equatable, Sendable {
        let device: Int32
        let fileNumber: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
    }

    /// The stamp of the file at `url` now, without following a link, or nil
    /// when nothing is there.
    static func stamp(of url: URL) -> Stamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return Stamp(
            device: info.st_dev,
            fileNumber: UInt64(info.st_ino),
            size: Int64(info.st_size),
            modifiedSeconds: info.st_mtimespec.tv_sec,
            modifiedNanoseconds: info.st_mtimespec.tv_nsec
        )
    }

    /// Runs `go version -m` on the files and returns what it printed, or nil
    /// when it could not run or ran out of time.
    typealias Inspector = @Sendable (_ go: URL, _ files: [URL], _ home: URL) -> String?

    /// What a test runs the policy with in place of this Mac's Go: the
    /// environment, where to look for the Go program, and its answer.
    nonisolated struct TestContext: Sendable {
        var environment: [String: String] = [:]
        var prefixes: [URL] = []
        var inspector: Inspector
    }

    /// `/usr/local/go`, where Go's own installer puts it. A test looks only
    /// where it says, so it never finds the Go on the Mac it runs on.
    static let systemGoRoot = URL(fileURLWithPath: "/usr/local/go", isDirectory: true)

    @TaskLocal static var testContext: TestContext?

    static let timeout: TimeInterval = 20
    /// Files handed to one `go version -m` run.
    static let batchSize = 64

    // MARK: Finding the folder and Go

    /// Go's bin folder, or nil when the value Go would use is not an
    /// absolute path. Tidied as text only.
    static func binFolder(environment: [String: String], home: URL) -> URL? {
        // Go's env file is opened only inside home and only where a limited
        // scan may read: `GOENV` can name a file in Documents, or on a share.
        let homePath = home.standardizedFileURL.path
        let fileValues = GoModuleCacheScanPolicy.goEnvFileValues(environment: environment, home: home) { file in
            // A link in home can still point out of it, so the file is opened
            // only where every link on the way stays inside home.
            guard PathContainment.isInside(file.path, homePath),
                  ProtectedLocations.isReadable(file, access: .limited, home: home),
                  ProtectedLocations.resolvedStayingInside(file.path, root: home) != nil else { return nil }
            return try? String(contentsOf: file, encoding: .utf8)
        }
        func value(_ name: String) -> String? {
            if let set = environment[name], !set.isEmpty { return set }
            if let set = fileValues[name], !set.isEmpty { return set }
            return nil
        }
        func folder(_ path: String) -> URL? {
            guard path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: GoModuleCacheScanPolicy.lexicalPath(path), isDirectory: true)
        }
        if let goBin = value("GOBIN") { return folder(goBin) }
        if let goPath = value("GOPATH") {
            guard let first = goPath.split(separator: ":", omittingEmptySubsequences: false).first else { return nil }
            return folder(String(first) + "/bin")
        }
        return folder(home.path + "/go/bin")
    }

    /// Whether Go's bin folder is somewhere a tool may be offered from:
    /// inside the home folder, outside every protected folder, and a real
    /// local folder reached through no link that no sync service keeps.
    static func acceptsBinFolder(_ folder: URL, home: URL) -> Bool {
        let path = folder.standardizedFileURL.path
        guard PathContainment.isInside(path, home.standardizedFileURL.path) else { return false }
        guard !ProtectedLocations.contains(folder, home: home),
              ProtectedLocations.isReadable(folder, access: .limited, home: home) else { return false }
        return GoModuleCacheScanPolicy.acceptsLocation(folder, home: home)
    }

    /// The Go program to ask, never one inside the bin folder being judged.
    static func goProgram(environment: [String: String], prefixes: [URL]) -> URL? {
        var candidates: [URL] = []
        if let goRoot = environment["GOROOT"], goRoot.hasPrefix("/") {
            candidates.append(URL(fileURLWithPath: goRoot).appendingPathComponent("bin/go"))
        }
        candidates += prefixes.map { $0.appendingPathComponent("bin/go") }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// This Mac's environment (with launchd's values), Homebrew's prefixes
    /// and the real Go, unless a test set its own.
    private static var settings: (environment: [String: String], prefixes: [URL], inspector: Inspector) {
        if let testContext { return (testContext.environment, testContext.prefixes, testContext.inspector) }
        return (
            GoModuleCacheScanPolicy.liveEnvironment,
            PackageManagerToolScanner.Roots.live().homebrewPrefixes + [systemGoRoot],
            liveInspector
        )
    }

    // MARK: Scan

    /// Every tool `go install` left in the bin folder, without sizes.
    static func installs(
        home: URL
    ) -> [CommandLineToolInstall] {
        let (environment, prefixes, inspector) = settings
        guard let folder = binFolder(environment: environment, home: home),
              acceptsBinFolder(folder, home: home) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let files = names.sorted().map { folder.appendingPathComponent($0) }.filter(isCandidateFile)
        return verified(files, home: home, environment: environment, prefixes: prefixes, inspector: inspector)
    }

    /// The files among `files` that Go says it installed from a released
    /// module, as tools.
    private static func verified(
        _ files: [URL],
        home: URL,
        environment: [String: String],
        prefixes: [URL],
        inspector: Inspector
    ) -> [CommandLineToolInstall] {
        guard !files.isEmpty, let go = goProgram(environment: environment, prefixes: prefixes) else { return [] }
        // Go's word is evidence about these files, so the Go that gives it is
        // never a file from the folder being judged (`GOROOT` set to `~/go`).
        // Compared with links followed, so a link to a Go in that folder, or
        // another spelling of the folder, is caught too.
        func resolvedFolder(_ url: URL) -> String {
            url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
        }
        let judged = Set(files.map(resolvedFolder))
        guard !judged.contains(resolvedFolder(go)) else { return [] }
        var tools: [CommandLineToolInstall] = []
        for start in stride(from: 0, to: files.count, by: batchSize) {
            let batch = Array(files[start..<min(start + batchSize, files.count)])
            // Stamped before Go reads the files and again after, so what Go
            // said is about the file the row will stand for. A file replaced
            // while Go ran gets no row.
            let before = batch.map(stamp(of:))
            guard let output = inspector(go, batch, home) else { continue }
            let modules = parse(versionOutput: output)
            for (file, stampBefore) in zip(batch, before) {
                guard let module = modules[file.path],
                      let stampBefore, stamp(of: file) == stampBefore else { continue }
                tools.append(CommandLineToolInstall(
                    name: file.lastPathComponent,
                    folder: file.standardizedFileURL,
                    shims: [],
                    launchAgents: [],
                    kept: [],
                    source: .goInstall,
                    note: "\(module.package) · \(module.version)",
                    goStamp: stampBefore
                ))
            }
        }
        return tools
    }

    /// A visible regular file with one name that the user owns and can run.
    /// Never a link, so nothing outside the folder is ever named. Never a
    /// file the user excluded in Settings, alone or with a folder above it:
    /// the scan and the gate both ask here, so an exclusion made after the
    /// scan stops the removal too.
    static func isCandidateFile(_ url: URL) -> Bool {
        guard !url.lastPathComponent.hasPrefix("."), !ExcludedPathsStore.isExcluded(url) else { return false }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG
            && info.st_nlink == 1
            && info.st_uid == getuid()
            && (info.st_mode & S_IXUSR) != 0
    }

    /// The programs in a `go version -m` listing that were installed from a
    /// released module, by the path Go printed for each.
    ///
    /// Each program starts with `<path>: go<version>` at the start of a
    /// line, followed by tab-indented lines. A program counts with a `path`
    /// line, and a `mod` line that gives a version starting with `v` and an
    /// `h1:` checksum.
    static func parse(versionOutput: String) -> [String: Module] {
        var result: [String: Module] = [:]
        var file: String?
        var package: String?
        var version: String?
        func finish() {
            if let file, let package, let version { result[file] = Module(package: package, version: version) }
            file = nil
            package = nil
            version = nil
        }
        for line in versionOutput.split(separator: "\n", omittingEmptySubsequences: true) {
            if !line.hasPrefix("\t") {
                finish()
                // A path may hold ": " itself, so the last one ends it.
                guard let separator = line.range(of: ": go", options: .backwards) else { continue }
                file = String(line[..<separator.lowerBound])
                continue
            }
            let fields = line.dropFirst().split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch fields.first {
            case "path" where fields.count == 2 && !fields[1].isEmpty:
                package = fields[1]
            case "mod" where fields.count == 4 && fields[2].hasPrefix("v") && fields[3].hasPrefix("h1:"):
                version = fields[2]
            default:
                continue
            }
        }
        finish()
        return result
    }

    // MARK: Gate

    /// The paths among `urls` a removal may move to the Trash: a tool's own
    /// file, read from disk and checked with Go again. `FileDeleter` hands
    /// over only the paths its caller marked as Go tools, and Go is asked
    /// only about files that sit directly in its bin folder.
    static func eligiblePaths(
        among urls: [URL],
        home: URL
    ) -> Set<String> {
        let (environment, prefixes, inspector) = settings
        guard let folder = binFolder(environment: environment, home: home) else { return [] }
        let folderPath = folder.standardizedFileURL.path
        let inFolder = urls
            .map(\.standardizedFileURL)
            .filter { $0.deletingLastPathComponent().path == folderPath }
        guard !inFolder.isEmpty, acceptsBinFolder(folder, home: home) else { return [] }
        let files = inFolder.filter(isCandidateFile)
        return Set(verified(files, home: home, environment: environment, prefixes: prefixes, inspector: inspector)
            .map(\.folder.path))
    }

    // MARK: Running Go

    /// `go version -m` with an absolute program path, argv and no shell.
    /// `GOTOOLCHAIN=local` keeps Go from fetching another toolchain, and
    /// `GOFLAGS` is emptied so no flag from the user's settings applies.
    static let liveInspector: Inspector = { go, files, home in
        let output = ProcessRunner.run(
            executablePath: go.path,
            arguments: ["version", "-m"] + files.map(\.path),
            timeout: timeout,
            environment: [
                "HOME": home.path,
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "LANG": "en_US.UTF-8",
                "GOTOOLCHAIN": "local",
                "GOFLAGS": "",
                "GOENV": "off"
            ]
        )
        // Go exits with an error when any one file is not a Go program, and
        // still prints the others, so the status is not the test: each file
        // counts only on the lines Go printed for it.
        guard let output, !output.timedOut else { return nil }
        return output.stdoutText
    }
}
