import Foundation
import Testing
@testable import Purge

/// Tools a package manager owns (#225): found from the manager's folders, each
/// with the manager's own command, and never a path Purge itself moves.
@Suite("Package-manager tool scanner")
struct PackageManagerToolScannerTests {
    private let fm = FileManager.default

    private func makeRoot() throws -> (root: URL, roots: PackageManagerToolScanner.Roots) {
        let root = fm.temporaryDirectory
            .appendingPathComponent("PackageManagerToolScannerTests-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        let home = root.appendingPathComponent("home", isDirectory: true)
        let brew = root.appendingPathComponent("homebrew", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: brew, withIntermediateDirectories: true)
        return (root, PackageManagerToolScanner.Roots(home: home, homebrewPrefixes: [brew]))
    }

    private func makeFolder(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func makeExecutable(_ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func receipt(_ onRequest: Bool, formula: String, version: String, prefix: URL) throws {
        let folder = prefix.appendingPathComponent("Cellar/\(formula)/\(version)", isDirectory: true)
        try makeFolder(folder)
        let json = #"{"installed_on_request":\#(onRequest),"installed_as_dependency":\#(!onRequest)}"#
        try Data(json.utf8).write(to: folder.appendingPathComponent("INSTALL_RECEIPT.json"))
    }

    // MARK: Homebrew

    @Test
    func homebrewListsOnlyFormulaeInstalledOnRequest() throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let prefix = roots.homebrewPrefixes[0]
        try makeExecutable(prefix.appendingPathComponent("bin/brew"))
        try receipt(true, formula: "jq", version: "1.7.1", prefix: prefix)
        try receipt(false, formula: "oniguruma", version: "6.9.9", prefix: prefix)
        try receipt(false, formula: "node", version: "20.0", prefix: prefix)
        try receipt(true, formula: "node", version: "22.0", prefix: prefix)

        let tools = PackageManagerToolScanner.homebrewFormulae(roots: roots)
        #expect(tools.map(\.name) == ["jq", "node"])
        let jq = try #require(tools.first)
        #expect(jq.command == "brew uninstall --formula jq")
        #expect(jq.executable?.path == prefix.appendingPathComponent("bin/brew").path)
        #expect(jq.arguments == ["uninstall", "--formula", "jq"])
        #expect(jq.environment["HOMEBREW_NO_AUTO_UPDATE"] == "1")
        // Without it `brew uninstall` also removes every formula nothing needs
        // any more, none of which the confirm sheet named.
        #expect(jq.environment["HOMEBREW_NO_AUTOREMOVE"] == "1")
        #expect(jq.environment["PATH"]?.hasPrefix(prefix.appendingPathComponent("bin").path + ":") == true)
        #expect(jq.locations.map(\.path) == [prefix.appendingPathComponent("Cellar/jq").path])
    }

    // MARK: npm

    @Test
    func npmUnderNvmSkipsBundledPackagesAndNamesTheNodeVersion() throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let node = roots.home.appendingPathComponent(".nvm/versions/node/v20.20.0", isDirectory: true)
        try makeExecutable(node.appendingPathComponent("bin/node"))
        try makeExecutable(node.appendingPathComponent("bin/npm"))
        let modules = node.appendingPathComponent("lib/node_modules", isDirectory: true)
        for name in ["npm", "corepack", "vercel", "@anthropic-ai/claude-code", ".bin"] {
            try makeFolder(modules.appendingPathComponent(name))
        }
        try fm.createSymbolicLink(at: modules.appendingPathComponent("linked-project"),
                                  withDestinationURL: roots.home)

        let tools = PackageManagerToolScanner.npmGlobals(roots: roots)
        #expect(tools.map(\.name) == ["@anthropic-ai/claude-code", "vercel"])
        let vercel = try #require(tools.last)
        #expect(vercel.context == "Node 20.20.0")
        #expect(vercel.command == "npm uninstall -g vercel")
        #expect(vercel.executable?.path == node.appendingPathComponent("bin/npm").path)
        #expect(vercel.environment["npm_config_prefix"] == node.path)
        #expect(vercel.environment["PATH"]?.hasPrefix(node.appendingPathComponent("bin").path + ":") == true)
    }

    @Test
    func npmWithNoNodeOffersTheCommandToCopyOnly() throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        try makeFolder(roots.homebrewPrefixes[0].appendingPathComponent("lib/node_modules/eas-cli"))

        let tools = PackageManagerToolScanner.npmGlobals(roots: roots)
        #expect(tools.map(\.name) == ["eas-cli"])
        #expect(tools.first?.canRun == false)
    }

    // MARK: pnpm

    /// One of pnpm 11's isolated installs: `global/v11/<hash>` links to a
    /// folder beside it with its own `package.json` and `node_modules`.
    private func pnpmInstall(_ hash: String, packageJSON: String, packages: [String], in pnpmHome: URL) throws {
        let global = pnpmHome.appendingPathComponent("global/v11", isDirectory: true)
        let target = global.appendingPathComponent("\(hash)-target", isDirectory: true)
        for name in packages {
            try makeFolder(target.appendingPathComponent("node_modules/\(name)"))
        }
        try makeFolder(target)
        try Data(packageJSON.utf8).write(to: target.appendingPathComponent("package.json"))
        try fm.createSymbolicLink(atPath: global.appendingPathComponent(hash).path, withDestinationPath: "./\(hash)-target")
    }

    @Test
    func pnpmListsOnlyAnInstallOfOnePackage() throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let pnpmHome = roots.home.appendingPathComponent("Library/pnpm", isDirectory: true)
        try makeExecutable(pnpmHome.appendingPathComponent("bin/pnpm"))
        try pnpmInstall("aaa", packageJSON: #"{"dependencies":{"typescript":"5.4.0"}}"#, packages: ["typescript"], in: pnpmHome)
        try pnpmInstall("bbb", packageJSON: #"{"dependencies":{"@scope/tool":"1.0.0"}}"#, packages: ["@scope/tool"], in: pnpmHome)
        // Added together with a comma: removing either removes both.
        try pnpmInstall("ccc", packageJSON: #"{"dependencies":{"eslint":"9.0.0","prettier":"3.0.0"}}"#,
                        packages: ["eslint", "prettier"], in: pnpmHome)
        // A tool pnpm fetched from its publisher, and a crate it built.
        try pnpmInstall("ddd", packageJSON: #"{"devDependencies":{"just":"aqua:casey/just"}}"#, packages: ["just"], in: pnpmHome)
        try pnpmInstall("eee", packageJSON: #"{"dependencies":{"crate:ripgrep":"14"}}"#, packages: ["crate:ripgrep"], in: pnpmHome)
        // Listed, but not there.
        try pnpmInstall("fff", packageJSON: #"{"dependencies":{"missing":"1.0.0"}}"#, packages: [], in: pnpmHome)
        // A folder pnpm has dropped its link to, waiting to be cleaned up.
        let global = pnpmHome.appendingPathComponent("global/v11", isDirectory: true)
        try makeFolder(global.appendingPathComponent("orphan-target/node_modules/orphan"))
        try Data(#"{"dependencies":{"orphan":"1.0.0"}}"#.utf8)
            .write(to: global.appendingPathComponent("orphan-target/package.json"))
        // A link that leaves pnpm's folder.
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try makeFolder(elsewhere.appendingPathComponent("node_modules/stray"))
        try Data(#"{"dependencies":{"stray":"1.0.0"}}"#.utf8).write(to: elsewhere.appendingPathComponent("package.json"))
        try fm.createSymbolicLink(atPath: global.appendingPathComponent("ggg").path, withDestinationPath: elsewhere.path)

        let tools = PackageManagerToolScanner.pnpmGlobals(roots: roots)
        #expect(tools.map(\.command) == ["pnpm remove -g @scope/tool", "pnpm remove -g typescript"])
        let typescript = try #require(tools.last)
        #expect(typescript.manager == .pnpm)
        #expect(typescript.arguments == ["remove", "-g", "typescript"])
        #expect(typescript.executable?.path == pnpmHome.appendingPathComponent("bin/pnpm").path)
        #expect(typescript.environment["PNPM_HOME"] == pnpmHome.path)
        #expect(typescript.environment["PATH"]?.hasPrefix(pnpmHome.appendingPathComponent("bin").path + ":") == true)
        // Through the hash link, which pnpm drops at once when it removes the package.
        #expect(typescript.locations.map(\.path) == [global.appendingPathComponent("aaa/node_modules/typescript").path])
        #expect(PackageManagerToolScanner.tools(roots: roots).contains(typescript))
    }

    /// A package added to the install after the scan would be removed with
    /// the one on the row, so nothing runs.
    @Test
    func pnpmRunsNothingOnceTheInstallHoldsAnotherPackage() async throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let pnpmHome = roots.home.appendingPathComponent("Library/pnpm", isDirectory: true)
        try makeExecutable(pnpmHome.appendingPathComponent("bin/pnpm"))
        try pnpmInstall("aaa", packageJSON: #"{"dependencies":{"eslint":"9.0.0"}}"#, packages: ["eslint"], in: pnpmHome)
        let tool = try #require(PackageManagerToolScanner.pnpmGlobals(roots: roots).first)
        #expect(PackageManagerToolScanner.pnpmStillOwnsAlone(tool))

        let ran = RunCount()
        let runner: PackageManagerUninstaller.Runner = { _, _, _ in
            ran.increment()
            return ProcessRunner.Output(status: 0, stdout: Data(), stderr: Data(), timedOut: false)
        }
        let target = pnpmHome.appendingPathComponent("global/v11/aaa-target", isDirectory: true)
        try makeFolder(target.appendingPathComponent("node_modules/prettier"))
        try Data(#"{"dependencies":{"eslint":"9.0.0","prettier":"3.0.0"}}"#.utf8)
            .write(to: target.appendingPathComponent("package.json"))
        #expect(!PackageManagerToolScanner.pnpmStillOwnsAlone(tool))
        // Nothing ran and the package is still there: a failure, so the row stays.
        guard case .failed = await PackageManagerUninstaller.uninstall(tool, runner: runner) else {
            Issue.record("a refused pnpm removal must read as failed")
            return
        }
        #expect(ran.count == 0)

        // Back to one package: the manager runs, and the folder is still there after.
        try Data(#"{"dependencies":{"eslint":"9.0.0"}}"#.utf8).write(to: target.appendingPathComponent("package.json"))
        #expect(await PackageManagerUninstaller.uninstall(tool, runner: runner) == .stillPresent)
        #expect(ran.count == 1)
    }

    private final class RunCount: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    @Test
    func olderPnpmListsEveryPackageInItsSharedProject() throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let pnpmHome = roots.home.appendingPathComponent("Library/pnpm", isDirectory: true)
        let shared = pnpmHome.appendingPathComponent("global/5", isDirectory: true)
        try makeFolder(shared.appendingPathComponent("node_modules/eslint"))
        try makeFolder(shared.appendingPathComponent("node_modules/prettier"))
        try Data(#"{"dependencies":{"eslint":"9.0.0","prettier":"3.0.0","gone":"1.0.0","--force":"1.0.0"}}"#.utf8)
            .write(to: shared.appendingPathComponent("package.json"))

        // No pnpm to run: no row, because the command run by hand would skip
        // the check Purge makes right before it.
        #expect(PackageManagerToolScanner.pnpmGlobals(roots: roots).isEmpty)
        try makeExecutable(roots.homebrewPrefixes[0].appendingPathComponent("bin/pnpm"))
        let tools = PackageManagerToolScanner.pnpmGlobals(roots: roots)
        #expect(tools.map(\.name) == ["eslint", "prettier"])
        #expect(tools.allSatisfy { $0.canRun })
    }

    /// With pnpm's global folder moved in its settings, `pnpm remove -g` would
    /// act on that folder, not the one Purge read, so nothing is offered.
    @Test(arguments: [
        (".npmrc", "global-dir=/somewhere/else\n"),
        ("Library/Preferences/pnpm/rc", "  global-dir = /somewhere/else\n"),
        (".config/pnpm/config.yaml", "globalDir: /somewhere/else\n")
    ])
    func pnpmOffersNothingWhenItsGlobalFolderIsMoved(file: String, text: String) throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let pnpmHome = roots.home.appendingPathComponent("Library/pnpm", isDirectory: true)
        try makeExecutable(pnpmHome.appendingPathComponent("bin/pnpm"))
        try pnpmInstall("aaa", packageJSON: #"{"dependencies":{"eslint":"9.0.0"}}"#, packages: ["eslint"], in: pnpmHome)
        let tool = try #require(PackageManagerToolScanner.pnpmGlobals(roots: roots).first)
        // The command names the folder that was read, in both spellings.
        let global = pnpmHome.appendingPathComponent("global").path
        #expect(tool.environment["npm_config_global_dir"] == global)
        #expect(tool.environment["pnpm_config_global_dir"] == global)

        let settings = roots.home.appendingPathComponent(file)
        try makeFolder(settings.deletingLastPathComponent())
        try Data(text.utf8).write(to: settings)
        #expect(PackageManagerToolScanner.pnpmGlobals(roots: roots).isEmpty)
        // A row from before the setting changed is refused at removal too.
        #expect(!PackageManagerToolScanner.pnpmStillOwnsAlone(tool))
    }

    /// The older layout's rows pass the check before the command, and pnpm runs.
    @Test
    func olderPnpmRowsStillRunTheirCommand() async throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let pnpmHome = roots.home.appendingPathComponent("Library/pnpm", isDirectory: true)
        try makeExecutable(pnpmHome.appendingPathComponent("pnpm"))
        let shared = pnpmHome.appendingPathComponent("global/5", isDirectory: true)
        try makeFolder(shared.appendingPathComponent("node_modules/eslint"))
        try makeFolder(shared.appendingPathComponent("node_modules/@scope/tool"))
        try Data(#"{"dependencies":{"eslint":"9.0.0","@scope/tool":"1.0.0"}}"#.utf8)
            .write(to: shared.appendingPathComponent("package.json"))

        let tools = PackageManagerToolScanner.pnpmGlobals(roots: roots)
        #expect(tools.map(\.name) == ["@scope/tool", "eslint"])
        #expect(tools.allSatisfy { $0.executable?.path == pnpmHome.appendingPathComponent("pnpm").path })
        #expect(tools.allSatisfy(PackageManagerToolScanner.pnpmStillOwnsAlone))
        let ran = RunCount()
        let runner: PackageManagerUninstaller.Runner = { _, _, _ in
            ran.increment()
            return ProcessRunner.Output(status: 0, stdout: Data(), stderr: Data(), timedOut: false)
        }
        #expect(await PackageManagerUninstaller.uninstall(tools[1], runner: runner) == .stillPresent)
        #expect(ran.count == 1)
    }

    /// `pnpm remove -g` goes by name, so a name two places hold is never offered:
    /// the removal could take the install the row did not show.
    @Test
    func pnpmNeverOffersANameHeldTwice() throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let pnpmHome = roots.home.appendingPathComponent("Library/pnpm", isDirectory: true)
        try makeExecutable(pnpmHome.appendingPathComponent("bin/pnpm"))
        // Alone in one install, and with another package in a second.
        try pnpmInstall("aaa", packageJSON: #"{"dependencies":{"eslint":"9.0.0"}}"#, packages: ["eslint"], in: pnpmHome)
        try pnpmInstall("bbb", packageJSON: #"{"dependencies":{"eslint":"9.0.0","prettier":"3.0.0"}}"#,
                        packages: ["eslint", "prettier"], in: pnpmHome)
        // Alone in one install, and a publisher's tool of the same name in another.
        try pnpmInstall("ccc", packageJSON: #"{"dependencies":{"just":"1.0.0"}}"#, packages: ["just"], in: pnpmHome)
        try pnpmInstall("ddd", packageJSON: #"{"devDependencies":{"just":"aqua:casey/just"}}"#, packages: ["just"], in: pnpmHome)
        try pnpmInstall("eee", packageJSON: #"{"dependencies":{"typescript":"5.4.0"}}"#, packages: ["typescript"], in: pnpmHome)
        #expect(PackageManagerToolScanner.pnpmGlobals(roots: roots).map(\.name) == ["typescript"])

        // The older layout holds the name too: a removal by name could act on either.
        let shared = pnpmHome.appendingPathComponent("global/5", isDirectory: true)
        try makeFolder(shared.appendingPathComponent("node_modules/typescript"))
        try makeFolder(shared.appendingPathComponent("node_modules/left-behind"))
        try Data(#"{"dependencies":{"typescript":"5.0.0","left-behind":"1.0.0"}}"#.utf8)
            .write(to: shared.appendingPathComponent("package.json"))
        // And with pnpm 11's folder there, nothing from the older one is offered.
        #expect(PackageManagerToolScanner.pnpmGlobals(roots: roots).isEmpty)
    }

    /// A row offered at the scan is refused once another install holds its name.
    @Test
    func pnpmRowIsRefusedOnceAnotherInstallHoldsItsName() throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let pnpmHome = roots.home.appendingPathComponent("Library/pnpm", isDirectory: true)
        try makeExecutable(pnpmHome.appendingPathComponent("bin/pnpm"))
        try pnpmInstall("aaa", packageJSON: #"{"dependencies":{"eslint":"9.0.0"}}"#, packages: ["eslint"], in: pnpmHome)
        let tool = try #require(PackageManagerToolScanner.pnpmGlobals(roots: roots).first)
        #expect(PackageManagerToolScanner.pnpmStillOwnsAlone(tool))
        try pnpmInstall("bbb", packageJSON: #"{"dependencies":{"eslint":"9.0.0","prettier":"3.0.0"}}"#,
                        packages: ["eslint", "prettier"], in: pnpmHome)
        #expect(!PackageManagerToolScanner.pnpmStillOwnsAlone(tool))
    }

    @Test
    func pnpmHomeComesFromTheEnvironmentOnlyInsideHome() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        typealias Roots = PackageManagerToolScanner.Roots
        #expect(Roots.configuredPnpmHome(environment: [:], home: home) == nil)
        #expect(Roots.configuredPnpmHome(environment: ["PNPM_HOME": "/Users/someone/.pnpm"], home: home)?.path
            == "/Users/someone/.pnpm")
        #expect(Roots.configuredPnpmHome(environment: ["PNPM_HOME": "/opt/pnpm"], home: home) == nil)
        #expect(Roots.configuredPnpmHome(environment: ["PNPM_HOME": "pnpm"], home: home) == nil)
        #expect(Roots.configuredPnpmHome(environment: ["PNPM_HOME": "/Users/someone/../other"], home: home) == nil)
    }

    // MARK: pipx, uv, Cargo

    @Test
    func pipxUvAndCargoInstallsAreListed() throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let home = roots.home
        try makeExecutable(home.appendingPathComponent(".local/bin/pipx"))
        try makeFolder(home.appendingPathComponent(".local/pipx/venvs/black"))
        try makeExecutable(home.appendingPathComponent(".local/bin/uv"))
        try makeFolder(home.appendingPathComponent(".local/share/uv/tools/ruff"))
        try makeExecutable(home.appendingPathComponent(".cargo/bin/cargo"))
        try makeExecutable(home.appendingPathComponent(".cargo/bin/rg"))
        let crates = #"{"installs":{"ripgrep 14.1.0 (registry+https://github.com/rust-lang/crates.io-index)":{"bins":["rg"]},"gone 1.0.0 (registry)":{"bins":["gone"]}}}"#
        try Data(crates.utf8).write(to: home.appendingPathComponent(".cargo/.crates2.json"))

        let tools = PackageManagerToolScanner.tools(roots: roots)
        #expect(tools.map(\.command) == ["pipx uninstall black", "uv tool uninstall ruff", "cargo uninstall ripgrep"])
        #expect(tools.allSatisfy { $0.canRun })
        #expect(tools.first { $0.manager == .pipx }?.environment["PIPX_HOME"]
            == home.appendingPathComponent(".local/pipx").path)
        #expect(tools.first { $0.manager == .cargo }?.locations.map(\.lastPathComponent) == ["rg"])
    }

    // MARK: Names

    @Test(arguments: [
        (PackageManager.homebrew, "-rf"), (.homebrew, "jq; rm"), (.homebrew, "../x"),
        (.npm, "--global"), (.npm, "@scope/"), (.npm, "a/b/c"),
        (.pipx, "-e"), (.uv, "x y"), (.cargo, "a.b")
    ])
    func optionLikeOrOddNamesAreRefused(manager: PackageManager, name: String) {
        #expect(!manager.isValidPackageName(name))
    }

    @Test(arguments: [
        (PackageManager.homebrew, "python@3.12"), (.homebrew, "libgit2"), (.npm, "@anthropic-ai/claude-code"),
        (.npm, "eas-cli"), (.pipx, "black"), (.uv, "ruff"), (.cargo, "cargo-edit")
    ])
    func realNamesAreAccepted(manager: PackageManager, name: String) {
        #expect(manager.isValidPackageName(name))
    }

    // MARK: Hand-off only

    /// A manager-owned tool is a hand-off: the delete engine refuses its
    /// folder, so nothing it lists can reach the Trash through Purge.
    @MainActor
    @Test func managerOwnedToolIsNeverAFileDeleterCandidate() async throws {
        let (root, roots) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let home = roots.home
        let node = home.appendingPathComponent(".nvm/versions/node/v20.20.0", isDirectory: true)
        try makeFolder(node.appendingPathComponent("lib/node_modules/vercel"))
        try makeFolder(home.appendingPathComponent(".local/pipx/venvs/black"))
        try makeFolder(home.appendingPathComponent(".local/share/uv/tools/ruff"))
        try makeExecutable(home.appendingPathComponent(".local/bin/black"))

        let tools = PackageManagerToolScanner.tools(roots: roots)
        #expect(tools.count == 3)
        let trash = FakeTrash()
        let report = try await FileDeleter(home: home, trash: trash.trash)
            .deleteUserSelectedFiles(at: tools.flatMap(\.locations))
        #expect(trash.trashedPaths.isEmpty)
        #expect(report.skippedItems.count == 3)
    }
}
