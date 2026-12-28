import Foundation

/// Lists the tools package managers installed (#225), from their folders on
/// disk. No manager runs to list anything: Homebrew's receipts, npm's global
/// `node_modules`, the pipx and uv tool folders, and Cargo's install record
/// already say what is there.
///
/// Each tool comes with the manager's own uninstall command, built from an
/// absolute program path and a fixed environment, because the app does not
/// inherit the user's shell `PATH`. Only Homebrew formulae installed on
/// request are listed: dependencies are Homebrew's call, and casks are apps
/// that Installed apps already lists.
nonisolated enum PackageManagerToolScanner {
    nonisolated struct Roots: Sendable {
        var home: URL
        var homebrewPrefixes: [URL]
        /// pnpm's home folder (#578). Nil means its macOS default,
        /// `~/Library/pnpm`.
        var pnpmHome: URL?

        static func live(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Roots {
            Roots(home: home, homebrewPrefixes: [
                URL(fileURLWithPath: "/opt/homebrew", isDirectory: true),
                URL(fileURLWithPath: "/usr/local", isDirectory: true)
            ], pnpmHome: configuredPnpmHome(environment: ProcessInfo.processInfo.environment, home: home))
        }

        /// `PNPM_HOME` when it names a folder inside the home folder. Purge
        /// can't see a value set only in a shell profile, but `pnpm setup`
        /// writes the default there, which is what nil falls back to.
        static func configuredPnpmHome(environment: [String: String], home: URL) -> URL? {
            guard let value = environment["PNPM_HOME"], value.hasPrefix("/") else { return nil }
            let url = URL(fileURLWithPath: value, isDirectory: true).standardizedFileURL
            return PathContainment.isInside(url.path, home.standardizedFileURL.path) ? url : nil
        }
    }

    /// Bundled with Node itself; removing either breaks every other package.
    static let npmBundledPackages: Set<String> = ["npm", "corepack"]

    /// Every tool found, without sizes, sorted by manager then name.
    static func tools(roots: Roots) -> [PackageManagerTool] {
        homebrewFormulae(roots: roots)
            + npmGlobals(roots: roots)
            + pnpmGlobals(roots: roots)
            + pipxVenvs(roots: roots)
            + uvTools(roots: roots)
            + cargoInstalls(roots: roots)
    }

    // MARK: Homebrew

    static func homebrewFormulae(roots: Roots) -> [PackageManagerTool] {
        var tools: [PackageManagerTool] = []
        for prefix in roots.homebrewPrefixes {
            let cellar = prefix.appendingPathComponent("Cellar", isDirectory: true)
            let brew = prefix.appendingPathComponent("bin/brew")
            let names = directoryNames(in: cellar).filter { PackageManager.homebrew.isValidPackageName($0) }
            // Each formula's receipts are read on their own, so side by side.
            let onRequest = ConcurrentMap.values(names) { name in
                isInstalledOnRequest(formula: cellar.appendingPathComponent(name, isDirectory: true))
            }
            for (name, isOnRequest) in zip(names, onRequest) where isOnRequest {
                let folder = cellar.appendingPathComponent(name, isDirectory: true)
                tools.append(tool(
                    .homebrew, name: name, locations: [folder], context: nil,
                    executable: executableIfPresent(brew),
                    environment: homebrewEnvironment(prefix: prefix, home: roots.home)
                ))
            }
        }
        return tools
    }

    /// What `brew` runs with: its own `bin` first on `PATH`, no auto-update, no
    /// hints, no cleanup pass, and no prompts. No autoremove either: by default
    /// `brew uninstall` goes on to remove every formula nothing needs any more,
    /// and the user only confirmed the tools the sheet names. Shared with the
    /// cask uninstall (`HomebrewCaskCatalog`, #254).
    static func homebrewEnvironment(prefix: URL, home: URL) -> [String: String] {
        environment(roots: Roots(home: home, homebrewPrefixes: [prefix]), path: [prefix.appendingPathComponent("bin").path], extra: [
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_AUTOREMOVE": "1",
            "HOMEBREW_NO_ENV_HINTS": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1",
            "NONINTERACTIVE": "1"
        ])
    }

    /// The Homebrew settings file that turns `HOMEBREW_NO_AUTOREMOVE` off
    /// again, or nil. `bin/brew` loads these three after the environment Purge
    /// passes, and a line in one wins. Homebrew reads each value as it stands,
    /// and takes these and an empty one for off. Any line that turns it off
    /// counts, in any folder the user's file may be read from: Homebrew skips a
    /// last line with no line break, so the last one doesn't always win.
    static func homebrewFileTurningAutoremoveOn(
        prefix: URL, home: URL,
        systemFile: URL = URL(fileURLWithPath: "/etc/homebrew/brew.env")
    ) -> URL? {
        var userFolders = [home.appendingPathComponent(".homebrew", isDirectory: true)]
        func turnsItOn(_ file: URL) -> Bool {
            guard let data = try? Data(contentsOf: file) else { return false }
            return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).reduce(false) { found, line in
                let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { return found }
                if parts[0] == "HOMEBREW_XDG_CONFIG_HOME", !parts[1].isEmpty {
                    userFolders.append(URL(fileURLWithPath: parts[1], isDirectory: true).appendingPathComponent("homebrew", isDirectory: true))
                }
                return found || parts[0] == "HOMEBREW_NO_AUTOREMOVE"
                    && ["", "0", "false", "no", "off", "nil"].contains(parts[1].lowercased())
            }
        }
        return [systemFile, prefix.appendingPathComponent("etc/homebrew/brew.env")].first(where: turnsItOn)
            ?? userFolders.map { $0.appendingPathComponent("brew.env") }.first(where: turnsItOn)
    }

    /// Whether any installed version's receipt says the user asked for it.
    static func isInstalledOnRequest(formula folder: URL) -> Bool {
        for version in directoryNames(in: folder) {
            let receipt = folder.appendingPathComponent(version).appendingPathComponent("INSTALL_RECEIPT.json")
            guard let data = try? Data(contentsOf: receipt),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if json["installed_on_request"] as? Bool == true { return true }
        }
        return false
    }

    // MARK: npm

    /// A Node install whose `lib/node_modules` holds global packages.
    nonisolated struct NodePrefix: Equatable, Sendable {
        let prefix: URL
        let context: String?
    }

    static func nodePrefixes(roots: Roots) -> [NodePrefix] {
        var prefixes = roots.homebrewPrefixes.map { NodePrefix(prefix: $0, context: nil) }
        let nvm = roots.home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        for version in directoryNames(in: nvm).sorted(by: { $0.compare($1, options: .numeric) == .orderedAscending }) {
            let shown = version.hasPrefix("v") ? String(version.dropFirst()) : version
            prefixes.append(NodePrefix(
                prefix: nvm.appendingPathComponent(version, isDirectory: true),
                context: String(localized: "Node \(shown)")
            ))
        }
        if let custom = npmrcPrefix(home: roots.home),
           !prefixes.contains(where: { $0.prefix.standardizedFileURL.path == custom.standardizedFileURL.path }) {
            prefixes.append(NodePrefix(prefix: custom, context: nil))
        }
        return prefixes
    }

    /// The `prefix=` line in `~/.npmrc`, when it names an absolute or `~` path.
    static func npmrcPrefix(home: URL) -> URL? {
        guard let text = try? String(contentsOf: home.appendingPathComponent(".npmrc"), encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0] == "prefix" else { continue }
            if parts[1].hasPrefix("/") { return URL(fileURLWithPath: parts[1], isDirectory: true) }
            if parts[1].hasPrefix("~/") { return home.appendingPathComponent(String(parts[1].dropFirst(2)), isDirectory: true) }
        }
        return nil
    }

    static func npmGlobals(roots: Roots) -> [PackageManagerTool] {
        let prefixes = nodePrefixes(roots: roots)
        // A prefix with no npm of its own (a custom ~/.npmrc one) uses the
        // first Node that has both node and npm.
        let fallback = prefixes.first { hasNodeAndNpm($0.prefix) }
        var tools: [PackageManagerTool] = []
        for node in prefixes {
            let modules = node.prefix.appendingPathComponent("lib/node_modules", isDirectory: true)
            let runner = hasNodeAndNpm(node.prefix) ? node.prefix : fallback?.prefix
            for name in npmPackageNames(in: modules) {
                tools.append(tool(
                    .npm, name: name,
                    locations: [modules.appendingPathComponent(name, isDirectory: true)],
                    context: node.context,
                    executable: runner.map { $0.appendingPathComponent("bin/npm") },
                    environment: environment(
                        roots: roots,
                        path: runner.map { [$0.appendingPathComponent("bin").path] } ?? [],
                        extra: ["npm_config_prefix": node.prefix.path, "npm_config_update_notifier": "false"]
                    )
                ))
            }
        }
        return tools
    }

    /// Package folders in a global `node_modules`, scoped ones as `@scope/name`.
    /// Links made by `npm link` point at the user's own projects and are left out.
    static func npmPackageNames(in modules: URL) -> [String] {
        var names: [String] = []
        for entry in directoryNames(in: modules) {
            if entry.hasPrefix("@") {
                let scope = modules.appendingPathComponent(entry, isDirectory: true)
                names += directoryNames(in: scope).map { "\(entry)/\($0)" }
            } else if !npmBundledPackages.contains(entry) {
                names.append(entry)
            }
        }
        return names.filter { PackageManager.npm.isValidPackageName($0) }
    }

    private static func hasNodeAndNpm(_ prefix: URL) -> Bool {
        executableIfPresent(prefix.appendingPathComponent("bin/node")) != nil
            && executableIfPresent(prefix.appendingPathComponent("bin/npm")) != nil
    }

    // MARK: pnpm

    /// pnpm's global packages (#578), read from its home folder.
    ///
    /// pnpm 11 and later keep each install in a folder of its own:
    /// `global/v11/<hash>` is a link to a sibling folder with its own
    /// `package.json` and `node_modules`. Packages added together with a
    /// comma share one folder, and `pnpm remove -g` on any of them removes
    /// them all, so only a folder that lists exactly one package is offered.
    /// Tools pnpm fetches from their publishers and crates it builds sit
    /// under `devDependencies` or carry a `crate:` name, and are left out.
    ///
    /// pnpm 10 and earlier keep every global package in one project,
    /// `global/5`, where removing one leaves the others.
    ///
    /// `pnpm remove -g` takes a name, not a folder, so a name is offered
    /// only when exactly one place holds it (`pnpmOfferedInstalls`).
    ///
    /// A row's location goes through the `<hash>` link, because pnpm drops
    /// the link at once and the folder behind it only later.
    static func pnpmGlobals(roots: Roots) -> [PackageManagerTool] {
        let pnpmHome = roots.pnpmHome ?? roots.home.appendingPathComponent("Library/pnpm", isDirectory: true)
        // pnpm can be told to keep global packages somewhere else. Then
        // `pnpm remove -g` would act on that folder, not the one read here,
        // so nothing is offered.
        guard !pnpmGlobalFolderIsConfigured(home: roots.home) else { return [] }
        let offered = pnpmOfferedInstalls(pnpmHome: pnpmHome)
        guard !offered.isEmpty else { return [] }
        // pnpm 11 keeps its program in `bin`; earlier ones in the home folder.
        let isolated = offered.contains { $0.project.deletingLastPathComponent().lastPathComponent == "v11" }
        let own = [pnpmHome.appendingPathComponent("bin/pnpm"), pnpmHome.appendingPathComponent("pnpm")]
        // Without a pnpm to run, no row: the other managers offer the command
        // to copy, but run by hand it would skip the check Purge makes right
        // before it, and pnpm 11 removes an install's packages together.
        guard let pnpm = firstExecutable((isolated ? own : own.reversed())
            + [roots.home.appendingPathComponent(".local/bin/pnpm")]
            + roots.homebrewPrefixes.map { $0.appendingPathComponent("bin/pnpm") }) else { return [] }
        // pnpm refuses to work unless its global bin folder is on `PATH`:
        // `bin` since pnpm 11, the home folder itself before. A pnpm that
        // Corepack starts needs `node`, which Homebrew's `bin` supplies.
        let path = [pnpmHome.appendingPathComponent("bin").path, pnpmHome.path]
            + [pnpm.deletingLastPathComponent().path]
            + roots.homebrewPrefixes.map { $0.appendingPathComponent("bin").path }
        // The global folder is named outright as well, in the spelling each
        // pnpm reads, so the command acts on the folder that was read.
        let globalFolder = pnpmHome.appendingPathComponent("global", isDirectory: true).path
        let environment = environment(roots: roots, path: path, extra: [
            "PNPM_HOME": pnpmHome.path,
            "npm_config_global_dir": globalFolder,
            "pnpm_config_global_dir": globalFolder
        ])
        return offered.map { install in
            tool(.pnpm, name: install.name, locations: [pnpmLocation(of: install.name, in: install.project)],
                 context: nil, executable: pnpm, environment: environment)
        }.sorted { $0.name < $1.name }
    }

    /// Where pnpm and npm keep the user's settings, any of which can move
    /// pnpm's global folder.
    static func pnpmSettingsFiles(home: URL) -> [URL] {
        [
            ".npmrc",
            "Library/Preferences/pnpm/rc",
            "Library/Preferences/pnpm/config.yaml",
            ".config/pnpm/rc",
            ".config/pnpm/config.yaml"
        ].map { home.appendingPathComponent($0) }
    }

    /// Whether any of the user's settings files sets pnpm's global folder
    /// (`global-dir`, or `globalDir` in pnpm's own file).
    static func pnpmGlobalFolderIsConfigured(home: URL) -> Bool {
        pnpmSettingsFiles(home: home).contains { file in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
            return text.split(whereSeparator: \.isNewline).contains { line in
                let key = line.trimmingCharacters(in: .whitespaces).lowercased()
                return key.hasPrefix("global-dir") || key.hasPrefix("globaldir")
            }
        }
    }

    /// One pnpm global package Purge may offer, and the project that holds it.
    nonisolated struct PnpmInstall: Equatable, Sendable {
        let name: String
        let project: URL
    }

    private static func pnpmLocation(of name: String, in project: URL) -> URL {
        project.appendingPathComponent("node_modules", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    /// The pnpm global packages a removal by name can only mean one way.
    ///
    /// `pnpm remove -g <name>` finds the install by name, so a name that two
    /// installs hold, or both layouts, could take an install the row never
    /// showed, with every package in it. Such a name is not offered at all.
    /// Once pnpm 11's `global/v11` exists, nothing from `global/5` is
    /// offered: a pnpm 11 program does not read it, and Purge can't tell
    /// which pnpm would run.
    static func pnpmOfferedInstalls(pnpmHome: URL) -> [PnpmInstall] {
        let isolated = pnpmHome.appendingPathComponent("global/v11", isDirectory: true)
        let shared = pnpmHome.appendingPathComponent("global/5", isDirectory: true)
        let links = pnpmInstallLinks(in: isolated)
        let sharedNames = pnpmPackageNames(in: shared, onlyPlainPackages: false) ?? []

        // How many installs, of either layout, list each name in any group.
        var holders: [String: Int] = [:]
        for hash in links {
            for name in pnpmEveryName(in: isolated.appendingPathComponent(hash, isDirectory: true)) {
                holders[name, default: 0] += 1
            }
        }
        for name in pnpmEveryName(in: shared) { holders[name, default: 0] += 1 }

        func isOffered(_ name: String, in project: URL) -> Bool {
            PackageManager.pnpm.isValidPackageName(name)
                && holders[name] == 1
                && FileManager.default.fileExists(atPath: pnpmLocation(of: name, in: project).path)
        }
        guard !FileManager.default.fileExists(atPath: isolated.path) else {
            return links.compactMap { hash in
                let project = isolated.appendingPathComponent(hash, isDirectory: true)
                guard let names = pnpmPackageNames(in: project, onlyPlainPackages: true), names.count == 1,
                      isOffered(names[0], in: project) else { return nil }
                return PnpmInstall(name: names[0], project: project)
            }
        }
        return sharedNames.filter { isOffered($0, in: shared) }.map { PnpmInstall(name: $0, project: shared) }
    }

    /// Whether a pnpm row is still one Purge would offer, read from disk
    /// right before `pnpm remove -g` runs: the same package in the same
    /// project, still alone in its install and held nowhere else.
    static func pnpmStillOwnsAlone(_ tool: PackageManagerTool) -> Bool {
        guard tool.manager == .pnpm, tool.locations.count == 1 else { return false }
        // The settings are read again too: a global folder moved since the
        // scan means the command would act somewhere else.
        guard let home = tool.environment["HOME"], home.hasPrefix("/"),
              !pnpmGlobalFolderIsConfigured(home: URL(fileURLWithPath: home, isDirectory: true)) else { return false }
        var project = tool.locations[0]
        for _ in tool.name.split(separator: "/") { project.deleteLastPathComponent() }
        guard project.lastPathComponent == "node_modules" else { return false }
        project.deleteLastPathComponent()
        // `<home>/global/5`, or `<home>/global/v11/<hash>`.
        var global = project.deletingLastPathComponent()
        if project.lastPathComponent != "5" {
            guard global.lastPathComponent == "v11" else { return false }
            global.deleteLastPathComponent()
        }
        guard global.lastPathComponent == "global" else { return false }
        let pnpmHome = global.deletingLastPathComponent()
        return pnpmOfferedInstalls(pnpmHome: pnpmHome).contains {
            $0.name == tool.name && $0.project.standardizedFileURL.path == project.standardizedFileURL.path
        }
    }

    /// Every name a pnpm global project lists, under any group.
    static func pnpmEveryName(in project: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: project.appendingPathComponent("package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var names: Set<String> = []
        for group in ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"] {
            names.formUnion(((json[group] as? [String: Any]) ?? [:]).keys)
        }
        return names
    }

    /// The `<hash>` links in pnpm's `global/v11`: visible entries that are
    /// links to a real folder directly beside them.
    static func pnpmInstallLinks(in folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { name in
            guard !name.hasPrefix(".") else { return false }
            let path = folder.appendingPathComponent(name).path
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return false }
            let resolved = URL(fileURLWithPath: target, relativeTo: folder).standardizedFileURL
            guard resolved.deletingLastPathComponent().path == folder.standardizedFileURL.path else { return false }
            return (try? FileManager.default.attributesOfItem(atPath: resolved.path))?[.type] as? FileAttributeType
                == .typeDirectory
        }.sorted()
    }

    /// The packages a pnpm global project's `package.json` lists under
    /// `dependencies`. With `onlyPlainPackages`, nil when it lists anything
    /// under another group, which is how pnpm records a publisher's tool.
    static func pnpmPackageNames(in project: URL, onlyPlainPackages: Bool) -> [String]? {
        guard let data = try? Data(contentsOf: project.appendingPathComponent("package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if onlyPlainPackages {
            for group in ["devDependencies", "optionalDependencies", "peerDependencies"] {
                if let other = json[group] as? [String: Any], !other.isEmpty { return nil }
            }
        }
        return ((json["dependencies"] as? [String: Any]) ?? [:]).keys.sorted()
    }

    // MARK: pipx, uv, Cargo

    static func pipxVenvs(roots: Roots) -> [PackageManagerTool] {
        let home = roots.home
        let pipxHomes = [
            home.appendingPathComponent(".local/pipx", isDirectory: true),
            home.appendingPathComponent("Library/Application Support/pipx", isDirectory: true)
        ]
        let pipx = firstExecutable([home.appendingPathComponent(".local/bin/pipx")]
            + roots.homebrewPrefixes.map { $0.appendingPathComponent("bin/pipx") })
        return pipxHomes.flatMap { pipxHome in
            let venvs = pipxHome.appendingPathComponent("venvs", isDirectory: true)
            return directoryNames(in: venvs)
                .filter { PackageManager.pipx.isValidPackageName($0) }
                .map { name in
                    tool(.pipx, name: name, locations: [venvs.appendingPathComponent(name, isDirectory: true)],
                         context: nil, executable: pipx,
                         environment: environment(roots: roots, path: pipx.map { [$0.deletingLastPathComponent().path] } ?? [],
                                                  extra: ["PIPX_HOME": pipxHome.path]))
                }
        }
    }

    static func uvTools(roots: Roots) -> [PackageManagerTool] {
        let home = roots.home
        let toolsRoot = home.appendingPathComponent(".local/share/uv/tools", isDirectory: true)
        let uv = firstExecutable([
            home.appendingPathComponent(".local/bin/uv"),
            home.appendingPathComponent(".cargo/bin/uv")
        ] + roots.homebrewPrefixes.map { $0.appendingPathComponent("bin/uv") })
        return directoryNames(in: toolsRoot)
            .filter { PackageManager.uv.isValidPackageName($0) }
            .map { name in
                tool(.uv, name: name, locations: [toolsRoot.appendingPathComponent(name, isDirectory: true)],
                     context: nil, executable: uv,
                     environment: environment(roots: roots, path: uv.map { [$0.deletingLastPathComponent().path] } ?? [],
                                              extra: ["UV_TOOL_DIR": toolsRoot.path, "UV_NO_PROGRESS": "1"]))
            }
    }

    /// Cargo records each `cargo install` in `~/.cargo/.crates2.json`, keyed
    /// `name version (source)`, with the programs it put in `~/.cargo/bin`.
    static func cargoInstalls(roots: Roots) -> [PackageManagerTool] {
        let cargoHome = roots.home.appendingPathComponent(".cargo", isDirectory: true)
        let bin = cargoHome.appendingPathComponent("bin", isDirectory: true)
        guard let data = try? Data(contentsOf: cargoHome.appendingPathComponent(".crates2.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let installs = json["installs"] as? [String: Any] else { return [] }
        let cargo = executableIfPresent(bin.appendingPathComponent("cargo"))
        return installs.keys.sorted().compactMap { key in
            guard let name = key.split(separator: " ").first.map(String.init),
                  PackageManager.cargo.isValidPackageName(name),
                  let entry = installs[key] as? [String: Any],
                  let bins = entry["bins"] as? [String] else { return nil }
            let locations = bins
                .filter { !$0.isEmpty && !$0.contains("/") }
                .map { bin.appendingPathComponent($0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !locations.isEmpty else { return nil }
            return tool(.cargo, name: name, locations: locations, context: nil, executable: cargo,
                        environment: environment(roots: roots, path: [bin.path], extra: ["CARGO_HOME": cargoHome.path]))
        }
    }

    // MARK: Helpers

    private static func tool(
        _ manager: PackageManager,
        name: String,
        locations: [URL],
        context: String?,
        executable: URL?,
        environment: [String: String]
    ) -> PackageManagerTool {
        PackageManagerTool(
            manager: manager,
            name: name,
            locations: locations.map(\.standardizedFileURL),
            context: context,
            executable: executable,
            arguments: Array(manager.commandPrefix.dropFirst()) + [name],
            environment: environment
        )
    }

    /// A fixed environment: the manager's own folder first on `PATH`, the
    /// user's home and name, and the manager's settings. Nothing else from
    /// the app's environment reaches the command.
    static func environment(roots: Roots, path: [String], extra: [String: String]) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var result: [String: String] = [
            "HOME": roots.home.path,
            "PATH": (path + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":"),
            "LANG": "en_US.UTF-8"
        ]
        for key in ["USER", "LOGNAME", "TMPDIR"] {
            if let value = inherited[key] { result[key] = value }
        }
        result.merge(extra) { _, new in new }
        return result
    }

    /// Visible folder names, not following links, sorted.
    static func directoryNames(in folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names
            .filter { name in
                guard !name.hasPrefix(".") else { return false }
                let path = folder.appendingPathComponent(name).path
                return (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
                    == .typeDirectory
            }
            .sorted()
    }

    private static func executableIfPresent(_ url: URL) -> URL? {
        FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private static func firstExecutable(_ candidates: [URL]) -> URL? {
        candidates.lazy.compactMap(executableIfPresent).first
    }
}
