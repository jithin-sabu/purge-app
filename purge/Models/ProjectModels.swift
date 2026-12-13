import Foundation
import SwiftUI

enum NodePackageManager: String, Hashable, Sendable {
    case npm
    case pnpm
    case yarn

    nonisolated var installCommand: String {
        switch self {
        case .npm: return "npm install"
        case .pnpm: return "pnpm install"
        case .yarn: return "yarn install"
        }
    }

    nonisolated static func detect(in projectDirectory: URL) -> NodePackageManager {
        if FileManager.default.fileExists(atPath: projectDirectory.appendingPathComponent("pnpm-lock.yaml").path) {
            return .pnpm
        }
        if FileManager.default.fileExists(atPath: projectDirectory.appendingPathComponent("yarn.lock").path) {
            return .yarn
        }
        if FileManager.default.fileExists(atPath: projectDirectory.appendingPathComponent("package-lock.json").path)
            || FileManager.default.fileExists(atPath: projectDirectory.appendingPathComponent("npm-shrinkwrap.json").path) {
            return .npm
        }
        return .npm
    }
}

nonisolated enum ProjectType: String, Hashable, Sendable, CaseIterable {
    case node
    case rust
    case flutter
    case xcode
    case python
    case androidGradle
    case elixir
    case swiftPackage
    case maven
    case gradleJVM
    case sbt
    case dotnet
    case composer
    case bundler
    case haskellStack
    case haskellCabal
    case zig
    case ocamlDune
    case cmake
    case terraform
    case godot
    case unity
    case unreal

    var displayName: String {
        switch self {
        case .node: return "Node"
        case .rust: return "Rust"
        case .flutter: return "Flutter"
        case .xcode: return "Xcode"
        case .python: return "Python"
        case .androidGradle: return "Android"
        case .elixir: return "Elixir"
        case .swiftPackage: return String(localized: "Swift Package")
        case .maven: return "Maven"
        case .gradleJVM: return "Gradle"
        case .sbt: return "sbt"
        case .dotnet: return ".NET"
        case .composer: return "PHP"
        case .bundler: return "Ruby"
        case .haskellStack: return "Haskell (Stack)"
        case .haskellCabal: return "Haskell (Cabal)"
        case .zig: return "Zig"
        case .ocamlDune: return "OCaml"
        case .cmake: return "CMake"
        case .terraform: return "Terraform"
        case .godot: return "Godot"
        case .unity: return "Unity"
        case .unreal: return "Unreal"
        }
    }
}

/// High-level grouping of removable folders tied to one project directory.
nonisolated enum DeletableArtifactKind: String, Hashable, Sendable, CaseIterable {
    case nodeModules = "node_modules"
    case venv
    case dotGradle = ".gradle"
    case target
    case pods = "Pods"
    case dartTool = ".dart_tool"
    case flutterBuild = "flutter-build"
    case elixirBuild = "_build"
    case elixirDeps = "deps"
    case nextBuild = ".next"
    case nuxtBuild = ".nuxt"
    case nuxtOutput = ".output"
    case svelteKitBuild = ".svelte-kit"
    case astroBuild = ".astro"
    case angularCache = ".angular"
    case turboCache = ".turbo"
    case parcelCache = ".parcel-cache"
    case viteCache = ".vite"
    case pytestCache = ".pytest_cache"
    case mypyCache = ".mypy_cache"
    case ruffCache = ".ruff_cache"
    case toxEnvironments = ".tox"
    case swiftPMBuild = ".build"
    case mavenTarget = "maven-target"
    case gradleBuild = "gradle-build"
    case sbtTarget = "sbt-target"
    case dotnetBin = "bin"
    case dotnetObj = "obj"
    case composerVendor = "vendor"
    case bundlerVendor = "bundler-vendor"
    case stackWork = ".stack-work"
    case cabalDist = "dist-newstyle"
    case zigCache = "zig-cache"
    case zigOut = "zig-out"
    case duneBuild = "dune-build"
    case cmakeBuild = "cmake-build"
    case terraformPlugins = ".terraform"
    case godotCache = ".godot"
    case unityLibrary = "unity-library"
    case unityTemp = "unity-temp"
    case unrealIntermediate = "unreal-intermediate"
    case unrealDerivedData = "unreal-derived-data"

    /// `explanations.json` lookup key, and the short label shown under a row.
    ///
    /// Held as a table rather than two switch statements so that adding an ecosystem
    /// means adding data in one place. A kind missing from the table still resolves,
    /// falling back to its raw value, so a typo degrades to a plain label instead of
    /// failing to compile or crashing.
    private static let metadata: [DeletableArtifactKind: (explanationKey: String, rowTag: String)] = [
        .nodeModules: ("node_modules", "Dependencies"),
        .venv: ("venv", "Python env"),
        .dotGradle: ("gradle-cache", "Gradle"),
        .target: ("target", "Rust build"),
        .pods: ("Pods", "Pods"),
        .dartTool: ("dart-tool", "Dart tool cache"),
        .flutterBuild: ("flutter-cache", "Flutter build"),
        .elixirBuild: ("elixir-build", "Elixir build"),
        .elixirDeps: ("elixir-deps", "Elixir deps"),
        .nextBuild: ("next-build", "Next.js build"),
        .nuxtBuild: ("nuxt-build", "Nuxt build"),
        .nuxtOutput: ("nuxt-output", "Nuxt output"),
        .svelteKitBuild: ("sveltekit-build", "SvelteKit build"),
        .astroBuild: ("astro-build", "Astro build"),
        .angularCache: ("angular-cache", "Angular cache"),
        .turboCache: ("turbo-cache", "Turborepo cache"),
        .parcelCache: ("parcel-cache", "Parcel cache"),
        .viteCache: ("vite-cache", "Vite cache"),
        .pytestCache: ("pytest-cache", "pytest cache"),
        .mypyCache: ("mypy-cache", "mypy cache"),
        .ruffCache: ("ruff-cache", "ruff cache"),
        .toxEnvironments: ("tox-environments", "tox envs"),
        .swiftPMBuild: ("swiftpm-build", "Swift build"),
        .mavenTarget: ("maven-target", "Maven build"),
        .gradleBuild: ("gradle-build", "Gradle build"),
        .sbtTarget: ("sbt-target", "sbt build"),
        .dotnetBin: ("dotnet-bin", ".NET build"),
        .dotnetObj: ("dotnet-obj", ".NET intermediate"),
        .composerVendor: ("composer-vendor", "PHP packages"),
        .bundlerVendor: ("bundler-vendor", "Ruby gems"),
        .stackWork: ("stack-work", "Stack build"),
        .cabalDist: ("cabal-dist", "Cabal build"),
        .zigCache: ("zig-cache", "Zig cache"),
        .zigOut: ("zig-out", "Zig output"),
        .duneBuild: ("dune-build", "Dune build"),
        .cmakeBuild: ("cmake-build", "CMake build"),
        .terraformPlugins: ("terraform-plugins", "Terraform plugins"),
        .godotCache: ("godot-cache", "Godot cache"),
        .unityLibrary: ("unity-library", "Unity Library"),
        .unityTemp: ("unity-temp", "Unity temp"),
        .unrealIntermediate: ("unreal-intermediate", "Unreal intermediate"),
        .unrealDerivedData: ("unreal-derived-data", "Unreal cache"),
    ]

    nonisolated var explanationKey: String {
        Self.metadata[self]?.explanationKey ?? rawValue
    }

    nonisolated var rowTag: String {
        NSLocalizedString(Self.metadata[self]?.rowTag ?? rawValue, comment: "Developer artifact label")
    }
}

/// One folder under a detected project shown in lists and selectable for deletion.
/// Why a project's otherwise Safe artifacts are offered only as Check First.
nonisolated enum ProjectCheckFirstReason: Hashable {
    /// Worked on within the default stale window, listed only because of Show all.
    case usedRecently
    /// A large build folder in a project worked on within the stale window. Only
    /// the kinds in `ProjectArtifactCatalog.offeredWhenRecentlyUsed` are listed
    /// this way, never `node_modules` or an environment.
    case recentBuildOutput
    /// The activity walk hit its limit, so recent use could not be ruled out.
    case tooBigToCheck
    /// In a folder the user added in Settings (#318), most often on a drive.
    /// Never part of Clean Safe Items or scheduled cleans, so the user picks it.
    case addedFolder

    /// One line for the project card header, which says why once for every folder.
    var summary: String {
        switch self {
        case .usedRecently:
            return String(localized: "Worked on in the last 6 months, so Purge won't clean it without asking.")
        case .recentBuildOutput:
            return String(localized: "Worked on recently, so only its large build folders are listed, and Purge won't clean them without asking.")
        case .tooBigToCheck:
            return String(localized: "Too big to check for recent changes, so Purge won't clean it without asking.")
        case .addedFolder:
            return String(localized: "In a folder you added, so Purge won't clean it without asking.")
        }
    }
}

nonisolated struct ProjectCacheArtifact: Identifiable, Hashable {
    var id: String { path.path }

    let kind: DeletableArtifactKind
    /// Path to delete.
    let path: URL
    let projectRoot: URL
    let sizeBytes: Int64
    let lastModified: Date
    var isSelected: Bool
    /// Initial SafetyInfo headline comes from explanations; reinstall command varies by artifact.
    /// Mutable so a reset to automatic can update it in place.
    var safetyInfo: SafetyInfo

    /// Filled asynchronously after filesystem scan completes.
    var reinstallSafety: ReinstallSafetyStatus

    /// Per-session Git cleanliness for the enclosing repo (`unknown` until resolved).
    var gitStatus: GitWorktreeStatus

    /// Why the scan held this artifact at Check First, if it did. Kept so a reset
    /// lands on Check First again instead of Safe.
    var checkFirstReason: ProjectCheckFirstReason?

    var formattedSize: String { formatBytes(sizeBytes) }
}

/// A collapsible Dev Tools group: multiple artifacts under one project root.
nonisolated struct ProjectGroup: Identifiable, Hashable {
    var id: String { rootPath.path }

    let displayName: String
    let rootPath: URL
    let inferredTypes: [ProjectType]

    /// Sorted by descending size elsewhere.
    var artifacts: [ProjectCacheArtifact]
    /// Captured during scanning, so rendering never walks the filesystem.
    var repositoryRoot: URL? = nil

    var reviewTitle: String {
        guard let repositoryRoot else { return displayName }
        let relative = rootPath.path.replacingOccurrences(of: repositoryRoot.path + "/", with: "", options: .anchored)
        return rootPath.path == repositoryRoot.path ? repositoryRoot.lastPathComponent
            : repositoryRoot.lastPathComponent + " / " + relative
    }

    var totalBytes: Int64 {
        artifacts.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }
}
