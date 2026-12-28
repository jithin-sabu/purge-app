import Foundation

/// Whether something on this Mac is using a build cache that a clean nobody is
/// watching is about to move.
///
/// A scheduled clean starts by itself when Purge opens, a Shortcuts automation can
/// run Clean Safe Junk, and Clean Safe Files on a notification can start minutes
/// after the tap, when its scan ends. Nobody looks at a list first. A build can be
/// writing to DerivedData just then, or a server started with `npx` can be running
/// from `~/.npm/_npx`. Both are Safe, so the clean asks this about every item, right
/// before the move, and leaves alone a build cache that is in use. Any other item is
/// free without a look: browsers and most apps keep their caches open all day.
///
/// Three signs count, because none of them is enough alone:
///
/// 1. A process has a file open, its working folder or its program in there
///    (`lsof`).
/// 2. A process names the folder, or something in it, on its command line.
///    Node reads a script and closes it, so a running `npx` server shows
///    nothing in `lsof`, only its path among its arguments.
/// 3. A build tool that keeps its cache there is running. Between two files,
///    `go build` has nothing open in its cache.
///
/// When either list can't be read the answer is `.unavailable`, and the item
/// stays: an empty answer is not proof that nothing is using it.
///
/// Both lists hold only the user's own processes, so another account's tool using
/// the cache is not seen.
///
/// The confirm sheet of a clean the user starts asks `usage(of:)` for the same
/// answer with the processes behind it, to name what is using a build cache and
/// offer to quit it (#567). That clean asks `check` again before each move too,
/// unless the user chose Clean Anyway.
nonisolated enum BuildCacheInUseCheck {
    enum Result: Equatable, Sendable {
        case free
        case inUse
        case unavailable

        /// Why the item stayed, as a localization key, or nil when it may go.
        var skipReason: String? {
            switch self {
            case .free: return nil
            case .inUse: return BuildCacheInUseCheck.inUseReasonKey
            case .unavailable: return BuildCacheInUseCheck.unavailableReasonKey
            }
        }
    }

    static let inUseReasonKey = "An app or tool is using this, so Purge left it alone."
    static let unavailableReasonKey = "Purge couldn't check whether an app or tool is using this, so it left it alone."

    /// One process: its whole command line, and the program that starts it.
    struct RunningCommand: Equatable, Sendable {
        let line: String
        /// Kept apart from the line, where a program in
        /// `/Applications/Android Studio.app` would end at its first space.
        let program: String
        /// True when only the program could be read. For an interpreter that hides
        /// the script it runs, so nothing can be ruled out.
        var argumentsAreMissing = false
        /// Zero in a list a test makes up.
        var pid: pid_t = 0
        /// When it started, in microseconds since 1970, read with the list.
        /// Nil when that could not be read.
        var startedAt: UInt64?
    }

    /// Returns each of the user's processes, or nil when they could not be read.
    typealias CommandLister = @Sendable () -> [RunningCommand]?

    static func check(
        _ folder: URL,
        home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        openFiles: OpenFileCheck.Lister = OpenFileCheck.liveListing,
        commands: CommandLister = liveCommands
    ) -> Result {
        switch usage(of: folder, home: home, openFiles: openFiles, commands: commands, namingEveryUser: false) {
        case .free: return .free
        case .inUse: return .inUse
        case .unavailable: return .unavailable
        }
    }

    // MARK: Who is using it

    /// One process that is using a build cache, for a sheet that names it (#567).
    struct User: Equatable, Sendable {
        let pid: pid_t
        /// The path it was started from, or the short name `lsof` gives when
        /// only that list has it.
        let program: String
        /// The build tool it runs, from the cache's row in `toolsByCacheFolder`,
        /// or nil when it only has a file open there or names the folder.
        let tool: String?
        /// When it started, as read with the process list. A Stop or Quit
        /// button is offered only while the process at this id still started
        /// then, so an id handed to another process after the list was read
        /// earns no button. Nil when it wasn't read: such a process is named,
        /// to keep its cache, and never offered Stop.
        var startedAt: UInt64?
    }

    /// `Result`, with the processes behind `.inUse`.
    enum Usage: Equatable, Sendable {
        case free
        case inUse([User])
        case unavailable
    }

    /// The same answer as `check`, with every process that counts. `check` stops
    /// at the first sign, so it reads the open files only when the command lines
    /// show nothing. A sheet that names the processes passes `namingEveryUser`
    /// and reads both lists.
    static func usage(
        of folder: URL,
        home: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
        openFiles: OpenFileCheck.Lister = OpenFileCheck.liveListing,
        commands: CommandLister = liveCommands,
        namingEveryUser: Bool = true
    ) -> Usage {
        let tools = toolsKeepingACache(at: folder.standardizedFileURL.path, home: home)
        guard !tools.isEmpty else { return .free }

        // An empty list is a failed read: this process is always in it.
        guard let running = commands(), !running.isEmpty else { return .unavailable }
        let spellings = OpenFileCheck.spellings(of: folder)
        var users: [User] = running.compactMap { command in
            let tool = tools.intersection(programNames(of: command)).min()
            guard tool != nil || names(command.line, anyOf: spellings) else { return nil }
            return User(pid: command.pid, program: command.program, tool: tool, startedAt: command.startedAt)
        }
        if !users.isEmpty, !namingEveryUser { return .inUse(users) }
        // An interpreter whose arguments can't be read could be running
        // anything, so the folder is never free. The open files are still
        // read: a process they show is proof, and "in use" is the better
        // answer for a clean that goes ahead when it can't tell (#567).
        let cantRuleOut = users.isEmpty
            && running.contains(where: { $0.argumentsAreMissing && isInterpreter(lastName(of: $0.program[...])) })

        guard let listing = openFiles() else { return users.isEmpty ? .unavailable : .inUse(users) }
        let known = Set(users.map(\.pid))
        for holder in OpenFileCheck.holders(in: listing, folders: Set(spellings)) where !known.contains(holder.pid) {
            let command = running.first { $0.pid == holder.pid }
            users.append(User(pid: holder.pid, program: command?.program ?? holder.command, tool: nil, startedAt: command?.startedAt))
        }
        if !users.isEmpty { return .inUse(users) }
        return cantRuleOut ? .unavailable : .free
    }

    // MARK: Command lines

    /// True when the command line holds one of the paths, as itself or with
    /// something below it. `/a/_npx2` does not name `/a/_npx`. Ignores case,
    /// like the default APFS volume.
    static func names(_ commandLine: String, anyOf paths: [String]) -> Bool {
        paths.contains { path in
            var rest = commandLine[...]
            while let match = rest.range(of: path, options: [.caseInsensitive, .literal]) {
                guard match.upperBound < rest.endIndex else { return true }
                if !isNameCharacter(rest[match.upperBound]) { return true }
                rest = rest[match.upperBound...]
            }
            return false
        }
    }

    /// Whether a character after a path continues its last name, so the path is
    /// another folder whose name starts the same way.
    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "-_.".contains(character)
    }

    /// The programs a command runs, lowercased: the program itself, and for an
    /// interpreter the first words after it too, where the script's name is. `npm`
    /// runs as `node /opt/homebrew/bin/npm`, and Gradle as `java … GradleDaemon`.
    static func programNames(of command: RunningCommand) -> Set<String> {
        let program = lastName(of: command.program[...])
        var names: Set<String> = [program]
        // Node tools can rename their process, so npm shows as "npm install".
        if let first = program.split(separator: " ").first { names.insert(String(first)) }
        guard isInterpreter(program) else { return names }

        let rest = command.line.hasPrefix(command.program) ? command.line.dropFirst(command.program.count) : command.line[...]
        names.formUnion(rest.split(separator: " ", omittingEmptySubsequences: true).prefix(scriptSearchLimit).map(lastName))
        if program == "java" {
            let line = rest.lowercased()
            names.formUnion(["gradle", "maven"].filter(line.contains))
        }
        return names
    }

    private static func isInterpreter(_ program: String) -> Bool {
        interpreters.contains { program == $0 || program.hasPrefix($0 + "3") }
    }

    /// The last part of a path, without a script's extension.
    private static func lastName(of word: Substring) -> String {
        let name = (String(word) as NSString).lastPathComponent.lowercased()
        for ending in ["-cli.js", ".js", ".cjs", ".mjs", ".rb", ".py"] where name.hasSuffix(ending) {
            return String(name.dropLast(ending.count))
        }
        return name
    }

    private static let interpreters: Set<String> = ["node", "python", "ruby", "java", "php", "sh", "bash", "zsh", "env"]

    /// How many words of an interpreter's command line are read for its script.
    /// Options come first, and a script's own arguments are not programs.
    private static let scriptSearchLimit = 8

    // MARK: Build tools

    private static let appleTools: Set<String> = [
        "xcode", "xcodebuild", "swbbuildservice", "xcbbuildservice", "xctest", "simulator", "simctl",
        "swift", "swiftc", "swift-build", "swift-test", "swift-run", "swift-package", "swift-frontend", "clang",
    ]

    /// The tools that read and write a shared cache while they run, by the
    /// folder under the home folder that holds it. Only these folders are
    /// checked. `BuildCacheInUseCheckTests` fails when a new Safe cache of a build
    /// tool has no row, in Dev Tools (`everySafeToolCacheHasARow`) or in
    /// `~/Library/Caches` (`everyKnownToolFolderInLibraryCachesHasARow`).
    static let toolsByCacheFolder: [(folder: String, tools: Set<String>)] = {
        let dart: Set<String> = ["dart", "flutter", "dartaotruntime"]
        let gradle: Set<String> = ["gradle", "gradlew"]
        let pnpm: Set<String> = ["pnpm", "pnpx"]
        let yarn: Set<String> = ["yarn", "yarnpkg", "corepack"]
        let go: Set<String> = ["go", "compile", "link"]
        let pip: Set<String> = ["pip", "pip3"]
        let ruby: Set<String> = ["gem", "bundle", "bundler"]
        let node: Set<String> = ["npm", "npx", "pnpm", "pnpx", "yarn", "yarnpkg", "bun", "bunx"]
        return [
            ("Library/Developer/Xcode/DerivedData", appleTools),
            ("Library/Developer/Xcode/DocumentationCache", appleTools),
            ("Library/Developer/XCTestDevices", appleTools),
            ("Library/Developer/CoreSimulator/Caches", appleTools),
            ("Library/Caches/com.apple.dt.Xcode", appleTools),
            ("Library/Caches/org.swift.swiftpm", appleTools),
            (".swiftpm", appleTools),
            (".npm", ["npm", "npx"]),
            (".cache/node/corepack", ["corepack", "pnpm", "pnpx", "yarn", "yarnpkg"]),
            (".pnpm-store", pnpm),
            ("Library/pnpm", pnpm),
            ("Library/Caches/pnpm", pnpm),
            ("Library/Caches/Yarn", yarn),
            (".yarn", yarn),
            (".bun", ["bun", "bunx"]),
            ("Library/Caches/deno", ["deno"]),
            (".cache/prisma", ["prisma", "npm", "npx", "pnpm", "yarn", "bun"]),
            (".cache/giget", ["giget", "nuxi", "npm", "npx", "pnpm", "yarn", "bun"]),
            (".expo", ["expo", "eas"]),
            (".cache/firebase", ["firebase"]),
            (".nvm/.cache", ["nvm"]),
            (".cargo", ["cargo", "rustc"]),
            ("Library/Caches/Mozilla.sccache", ["sccache"]),
            ("Library/Caches/go-build", go),
            (".cache/go-build", go),
            (".gradle", gradle),
            (".android", gradle),
            (".m2", ["mvn", "mvnw", "maven"]),
            (".ivy2", ["sbt"]),
            ("Library/Caches/pip", pip),
            (".cache/pip", pip),
            (".cache/uv", ["uv", "uvx"]),
            (".cache/pre-commit", ["pre-commit"]),
            (".cache/prek", ["prek"]),
            (".pyenv/cache", ["pyenv", "python-build"]),
            (".rbenv/cache", ["rbenv", "ruby-build"]),
            (".gem", ruby),
            (".bundle", ruby),
            ("Library/Caches/Homebrew", ["brew"]),
            ("Library/Caches/CocoaPods", ["pod"]),
            (".cocoapods", ["pod"]),
            (".pub-cache", dart),
            (".dartServer", dart),
            (".composer", ["composer", "composer.phar"]),
            ("Library/Caches/composer", ["composer", "composer.phar"]),
            (".nuget", ["dotnet", "nuget", "msbuild"]),
            (".hex", ["mix", "rebar3", "beam.smp"]),
            (".cache/rebar3", ["rebar3", "beam.smp"]),
            (".cabal", ["cabal", "ghc"]),
            (".stack", ["stack", "ghc"]),
            (".opam", ["opam"]),
            (".terraform.d", ["terraform", "tofu"]),
            (".cache/act", ["act"]),
            (".cache/bazel", ["bazel", "bazelisk"]),
        ] + [
            // Folders App Caches lists in `~/Library/Caches` by name.
            ("DerivedData", appleTools),
            ("swift-build", appleTools),
            ("swift-frontend", appleTools),
            ("swiftpm", appleTools),
            ("Swift Package Cache", appleTools),
            ("node-gyp", node.union(["node-gyp"])),
            ("typescript", ["tsc", "tsserver", "typingsinstaller"]),
            ("checkpoint-nodejs", node.union(["prisma"])),
            ("prisma-nodejs", node.union(["prisma"])),
            ("npm", ["npm", "npx"]),
            ("npm-cache", ["npm", "npx"]),
            ("npm-npx-cache", ["npm", "npx"]),
            ("corepack", node.union(["corepack"])),
            ("corepack-cache", node.union(["corepack"])),
            ("pnpm-store", pnpm),
            ("yarn-cache", yarn),
            ("berry", yarn),
            ("bun-install", ["bun", "bunx"]),
            ("volta", node.union(["volta", "volta-shim"])),
            ("mise", ["mise"]),
            ("rtx", ["rtx", "mise"]),
            ("turbo-cache", ["turbo"]),
            ("nx-cache", ["nx"]),
            ("moon-cache", ["moon"]),
            ("vite-cache", ["vite"]),
            ("parcel-cache", ["parcel"]),
            ("jest-cache", ["jest"]),
            ("jest_cache", ["jest"]),
            ("vitest-cache", ["vitest"]),
            ("ruff-cache", ["ruff"]),
            ("mypy-cache", ["mypy", "dmypy"]),
            ("pre-commit", ["pre-commit"]),
            ("cargo", ["cargo", "rustc"]),
            ("gradle-cache", gradle),
            ("kotlin-build", gradle.union(["kotlinc"])),
            ("pub-cache", dart),
            ("flutter_cache", dart),
            ("rubygems", ruby),
            ("bundler", ruby),
            ("pod-cache", ["pod"]),
            ("homebrew-cache", ["brew"]),
            ("terraform", ["terraform", "tofu"]),
            ("act", ["act"]),
            ("github-actions", ["act"]),
            ("rebar3", ["rebar3", "beam.smp"]),
            ("Rebar3 Cache", ["rebar3", "beam.smp"]),
            ("Hex Package Cache", ["mix", "rebar3", "beam.smp"]),
        ].map { ("Library/Caches/\($0.0)", $0.1) }
    }()

    /// The tools whose cache is in `path`, or that keep one inside it. The clang
    /// module cache sits outside the home folder and belongs to Apple's tools.
    static func toolsKeepingACache(at path: String, home: String) -> Set<String> {
        let path = path.lowercased()
        var tools = Set<String>()
        for entry in toolsByCacheFolder {
            let folder = "\(home)/\(entry.folder)".lowercased()
            if PathContainment.isSameOrInside(path, folder) || PathContainment.isInside(folder, path) {
                tools.formUnion(entry.tools)
            }
        }
        if DeletionSafetyPolicy.clangModuleCachePaths.contains(where: { PathContainment.isSameOrInside(path, $0.lowercased()) }) {
            tools.formUnion(appleTools)
        }
        return tools
    }

    /// The user's own processes, read from the kernel. `ps` can't do this in one go:
    /// it cuts every column but the last, and reading it twice leaves a moment where
    /// a tool can start and be seen only in part. Here a process's program and
    /// arguments come together, already apart from each other.
    static let liveCommands: CommandLister = {
        guard let pids = userProcesses() else { return nil }
        // As large as arguments can get, so none are cut. Used again for each process.
        var limit: Int32 = 0
        var limitSize = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.argmax", &limit, &limitSize, nil, 0) == 0, limit > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(limit))
        return pids.compactMap { pid in
            record(of: pid, startTime: startTime(of:)) {
                var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
                var size = buffer.count
                if sysctl(&name, 3, &buffer, &size, nil, 0) == 0, let command = command(fromArguments: buffer[..<size]) {
                    return command
                }
                // Its arguments can't be read, but its program may be. A process that
                // has ended since it was listed has neither, and uses nothing.
                var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
                let program = String(cString: path)
                return RunningCommand(line: program, program: program, argumentsAreMissing: true)
            }
        }
    }

    /// One process's command, with the start time of the process it was read
    /// from.
    ///
    /// The start time is read before the command and again after. When both
    /// agree, the command and the start time belong to one process. When they
    /// differ, the id changed hands during the read, so the command is read
    /// again against the new start time, up to three times in all.
    ///
    /// A command is never thrown away for this. It may be the new process's,
    /// and that process may be using a cache, so it stays in the list and
    /// keeps the cache where it is. Only its start time is left out when the
    /// reads never agree, and a process with no start time gets no Stop.
    static func record(
        of pid: pid_t,
        startTime: (pid_t) -> UInt64?,
        read: () -> RunningCommand?
    ) -> RunningCommand? {
        var before = startTime(pid)
        var last: RunningCommand?
        for _ in 0..<3 {
            // Nothing to read: the process has ended, and uses nothing.
            guard var command = read() else { return last }
            command.pid = pid
            command.startedAt = nil
            let after = startTime(pid)
            if after == before {
                command.startedAt = before
                return command
            }
            last = command
            before = after
        }
        return last
    }

    /// When a process started, in microseconds since 1970, or nil when it has
    /// ended. To the microsecond, so a process id reused within the same
    /// second still reads as another process.
    static func startTime(of pid: pid_t) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    /// The process ids of the user's own processes, or nil when they can't be listed.
    private static func userProcesses() -> [pid_t]? {
        var capacity = 4096
        while capacity <= 1 << 20 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let bytes = proc_listpids(
                UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(capacity * MemoryLayout<pid_t>.stride)
            )
            guard bytes > 0 else { return nil }
            let count = Int(bytes) / MemoryLayout<pid_t>.stride
            // A full list may have been cut short.
            if count < capacity { return pids[..<count].filter { $0 > 0 } }
            capacity *= 4
        }
        return nil
    }

    /// One process from what `KERN_PROCARGS2` returns: the number of arguments, the
    /// path that was run, padding, then each argument ended by a zero byte.
    static func command(fromArguments bytes: ArraySlice<UInt8>) -> RunningCommand? {
        let countSize = MemoryLayout<Int32>.size
        guard bytes.count > countSize else { return nil }
        let count = Int(bytes.prefix(countSize).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var rest = bytes.dropFirst(countSize)
        guard let pathEnd = rest.firstIndex(of: 0) else { return nil }
        rest = rest[pathEnd...].drop { $0 == 0 }

        var arguments: [String] = []
        while arguments.count < count, !rest.isEmpty {
            let end = rest.firstIndex(of: 0) ?? rest.endIndex
            // Decoded leniently: one odd byte must not hide the process.
            arguments.append(String(decoding: rest[..<end], as: UTF8.self))
            rest = rest[end...].dropFirst()
        }
        guard let program = arguments.first, !program.isEmpty else { return nil }
        return RunningCommand(line: arguments.joined(separator: " "), program: program)
    }
}
