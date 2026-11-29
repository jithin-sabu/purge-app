import AppKit
import Foundation

/// Bounds for locally downloaded AI models.
///
/// These live in hidden directories and app folders outside the Large Files
/// scan roots, so they need their own roots and their own deletion gate. Kept
/// separate from `LargeFileScanPolicy` because a model row stands for several
/// files at once — an Ollama model is a manifest plus the blobs it owns, a
/// Hugging Face model is a folder of blobs plus the snapshots that link into
/// them — and the eligibility rule has to admit those by their content-addressed
/// names.
///
/// Every row here is Check First by construction: Large Files rows are picked
/// one by one and never feed Clean Safe Items or a scheduled clean.
nonisolated enum AIModelScanPolicy {
    /// Where a model came from. The app or library that downloaded it, which is
    /// what the row shows as its location, and what decides how its folder is
    /// cut into models.
    nonisolated enum Store: String, CaseIterable, Hashable, Sendable {
        case ollama
        case lmStudio
        /// `huggingface_hub`, transformers, MLX and everything else that uses the
        /// Python Hub cache.
        case huggingFaceHub
        /// swift-transformers' `HubApi`, which downloads under Documents.
        case swiftTransformers
        /// An app's own model folder under `~/Library/Caches/huggingface`, with
        /// an `index.json` naming what it installed (#157).
        case huggingFaceAppCache
        case pyTorchHub
        case whisper
        case gpt4All
        case jan
        case diffusionBee
        case drawThings
        /// Gemini Nano, which Chrome downloads into `OptGuideOnDeviceModel`
        /// beside its profiles, one copy per channel (#472).
        case chromeOnDeviceModel
        /// Weight files found outside any store above, in the places Large
        /// Files does not walk. Shown by the folder they sit in.
        case looseWeights

        /// Product names, not translated. Empty for loose weights, whose rows
        /// show the folder they sit in instead.
        nonisolated var displayName: String {
            switch self {
            case .ollama: return "Ollama"
            case .lmStudio: return "LM Studio"
            case .huggingFaceHub: return "Hugging Face"
            case .swiftTransformers: return "Hugging Face"
            case .huggingFaceAppCache: return "Hugging Face"
            case .pyTorchHub: return "PyTorch Hub"
            case .whisper: return "Whisper"
            case .gpt4All: return "GPT4All"
            case .jan: return "Jan"
            case .diffusionBee: return "DiffusionBee"
            case .drawThings: return "Draw Things"
            case .chromeOnDeviceModel: return "Chrome"
            case .looseWeights: return ""
            }
        }

        /// What happens to the app's own list of models when a row is trashed.
        /// Shown on the row and in the confirm sheet, so the user knows when an
        /// app may still claim a model that is gone.
        nonisolated var explanation: String {
            switch self {
            case .ollama:
                return String(localized: "Model downloaded with Ollama. Its manifest goes with its weights, so Ollama stops listing it. Pull it again to get it back.")
            case .lmStudio:
                return String(localized: "Model downloaded with LM Studio. The whole model folder goes, and LM Studio stops listing it. Download it again in LM Studio.")
            case .huggingFaceHub:
                return String(localized: "Model downloaded through the Hugging Face Hub. Every cached version goes with it, and the next use downloads it again. A project folder that older Hugging Face tools filled with links to this cache stops working until then.")
            case .swiftTransformers:
                return String(localized: "Model an app downloaded through the Hugging Face Hub. The next use downloads it again.")
            case .huggingFaceAppCache:
                return String(localized: "Model an app downloaded into its Hugging Face cache. Purge can't change the app's own list of installed models, so the app may still show it as installed until it checks.")
            case .pyTorchHub:
                return String(localized: "Model downloaded by PyTorch Hub. The next use downloads it again.")
            case .whisper:
                return String(localized: "Model downloaded by OpenAI Whisper. The next use downloads it again.")
            case .gpt4All:
                return String(localized: "Model downloaded with GPT4All. Download it again in GPT4All.")
            case .jan:
                return String(localized: "Model downloaded with Jan. Jan may still list it until it checks its models folder. Download it again in Jan.")
            case .diffusionBee:
                return String(localized: "Model downloaded with DiffusionBee. Download it again in DiffusionBee.")
            case .drawThings:
                return String(localized: "Model in Draw Things' models folder. It may be one you imported or trained, which can't be downloaded again. Draw Things may still list it until it checks its models folder.")
            case .chromeOnDeviceModel:
                return String(localized: "Gemini Nano, the model Chrome downloads for its built-in AI features. Turn off On-device AI in Chrome's settings first, or Chrome may download it again. Turning it off also makes Chrome remove the model itself.")
            case .looseWeights:
                return String(localized: "Model weights outside any model store Purge knows. The folder they sit in names the app that downloaded them, and that app may still list the model as installed.")
            }
        }

        /// Stores whose rows the generic folder walk cuts. Ollama has its own
        /// manifest parser, the Hub its own layout, Chrome one fixed folder, and
        /// the loose sweep its own rules, so they are left out here.
        nonisolated static var folderStores: [Store] {
            [.lmStudio, .swiftTransformers, .huggingFaceAppCache, .pyTorchHub, .whisper, .gpt4All, .jan, .diffusionBee, .drawThings]
        }
    }

    // MARK: - Roots

    /// The environment the store roots are read from: Purge's own, with
    /// `OLLAMA_MODELS` filled in from launchd when Purge started without it
    /// (#318). The scanner, this gate and the command-line tool gate all
    /// default to it, so a model the scan lists is one the gate takes.
    nonisolated static var modelEnvironment: [String: String] {
        LaunchdEnvironment.merged(into: ProcessInfo.processInfo.environment)
    }

    /// Ollama honours `OLLAMA_MODELS` for users who move the store to an
    /// external drive, so the default path is a fallback rather than a given.
    /// Ollama.app reads it from launchd (`launchctl setenv`), which is why
    /// `modelEnvironment` looks there too.
    ///
    /// A value that names `/`, the home folder or a folder above it is
    /// ignored: no store sits there, and the gate below would open on far
    /// more than models (#318 review).
    nonisolated static func ollamaRoot(
        home: URL,
        environment: [String: String] = AIModelScanPolicy.modelEnvironment
    ) -> URL {
        if let override = environment["OLLAMA_MODELS"], !override.isEmpty {
            let root = expanded(override)
            let homePath = home.standardizedFileURL.path
            if root.path != "/", !PathContainment.isSameOrInside(homePath, root.path) {
                return root
            }
        }
        return home.appendingPathComponent(".ollama/models", isDirectory: true).standardizedFileURL
    }

    /// The two folders every Ollama store holds: `blobs` for the weights, named
    /// by digest, and `manifests` for the models that use them. Ollama files a
    /// model pulled from another registry under `manifests/<host>` (`hf.co`),
    /// so the folder for its own registry is not required.
    nonisolated static let ollamaStoreFolders: Set<String> = ["blobs", "manifests"]

    /// Whether a folder is shaped like an Ollama store, read from the names of
    /// its entries that are not regular files: folders, and links, so a store
    /// with a linked `manifests` is still a store. Names are compared without
    /// case, as APFS compares them by default. Large Files skips such a folder
    /// even when Purge doesn't know it is Ollama's, such as `OLLAMA_MODELS` set
    /// only in a shell profile while Purge started from the Dock. Trashing one
    /// blob from it breaks every model that uses the blob, and Ollama goes on
    /// listing them.
    nonisolated static func isOllamaStore(folderNames: some Sequence<String>) -> Bool {
        ollamaStoreFolders.isSubset(of: Set(folderNames.lazy.map { $0.lowercased() }))
    }

    /// Whether a folder on disk is shaped like an Ollama store, read the way
    /// the Large Files walk reads it, so the walk and the delete gate always
    /// agree. False for a folder that can't be listed.
    nonisolated static func isOllamaStore(_ folder: URL) -> Bool {
        guard let entries = DirectoryListing.entries(of: folder.path) else { return false }
        return isOllamaStore(folderNames: entries.lazy.filter { !$0.isRegularFile }.map(\.name))
    }

    /// Whether any folder above `url` is shaped like an Ollama store. Large
    /// Files' delete gate asks this, so a blob never goes alone, even from a
    /// row saved before the walk knew the shape. The walk asks it of each
    /// root, so a root inside a store lists nothing the gate would refuse.
    ///
    /// A folder above that can't be listed counts as a store: it may be one,
    /// such as a store whose read permission was taken away after the scan. A
    /// link counts as neither, because the listing doesn't follow it; the gate
    /// also asks this of the real path, which passes through where it leads.
    nonisolated static func isInsideOllamaStore(_ url: URL) -> Bool {
        var folder = url.standardizedFileURL.deletingLastPathComponent()
        while folder.path != "/", !folder.path.isEmpty {
            if let entries = DirectoryListing.entries(of: folder.path) {
                if isOllamaStore(folderNames: entries.lazy.filter { !$0.isRegularFile }.map(\.name)) { return true }
            } else if !isLink(folder) {
                return true
            }
            folder = folder.deletingLastPathComponent()
        }
        return false
    }

    private nonisolated static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    /// Current LM Studio location first, then the pre-0.3 cache location. Both
    /// are checked because an upgrade leaves the old directory behind.
    nonisolated static func lmStudioRoots(home: URL) -> [URL] {
        [
            home.appendingPathComponent(".lmstudio/models", isDirectory: true),
            home.appendingPathComponent(".cache/lm-studio/models", isDirectory: true)
        ].map(\.standardizedFileURL)
    }

    /// The Python Hub cache. `HF_HUB_CACHE` names the hub folder itself,
    /// `HF_HOME` the folder it sits in; `huggingface_hub` reads them in that
    /// order and so does this.
    nonisolated static func huggingFaceHubRoot(
        home: URL,
        environment: [String: String] = AIModelScanPolicy.modelEnvironment
    ) -> URL {
        if let override = environment["HF_HUB_CACHE"], !override.isEmpty {
            return expanded(override)
        }
        if let hfHome = environment["HF_HOME"], !hfHome.isEmpty {
            return expanded(hfHome).appendingPathComponent("hub", isDirectory: true)
        }
        return home.appendingPathComponent(".cache/huggingface/hub", isDirectory: true).standardizedFileURL
    }

    nonisolated static func roots(
        for store: Store,
        home: URL,
        environment: [String: String] = AIModelScanPolicy.modelEnvironment
    ) -> [URL] {
        func under(_ relative: String) -> URL {
            home.appendingPathComponent(relative, isDirectory: true).standardizedFileURL
        }
        switch store {
        case .ollama:
            return [ollamaRoot(home: home, environment: environment)]
        case .lmStudio:
            return lmStudioRoots(home: home)
        case .huggingFaceHub:
            return [huggingFaceHubRoot(home: home, environment: environment)]
        case .swiftTransformers:
            return [under("Documents/huggingface/models")]
        case .huggingFaceAppCache:
            return [under("Library/Caches/huggingface/models")]
        case .pyTorchHub:
            return [under(".cache/torch/hub/checkpoints")]
        case .whisper:
            return [under(".cache/whisper")]
        case .gpt4All:
            return [under("Library/Application Support/nomic.ai/GPT4All")]
        case .jan:
            // Current location first, then the pre-0.5 one an upgrade leaves behind.
            return [under("Library/Application Support/Jan/data/models"), under("jan/models")]
        case .diffusionBee:
            // Only the downloads. `~/.diffusionbee/custom_models` holds the
            // models the user imported, which can't be downloaded again, and
            // `~/.diffusionbee/images` the pictures the user made.
            return [under(".diffusionbee/downloads")]
        case .drawThings:
            return [under("Library/Containers/com.liuliu.draw-things/Data/Documents/Models")]
        case .chromeOnDeviceModel:
            // The channels' user data folders. Only the model folder inside
            // each is ever a row; the profiles beside it never are.
            return ChromeChannel.allCases.map { chromeUserDataFolder($0, home: home) }
        case .looseWeights:
            return looseWeightRoots(home: home)
        }
    }

    /// Every store root except the loose sweep's. These are the folders whose
    /// contents are models and nothing else.
    nonisolated static func allRoots(
        home: URL,
        environment: [String: String] = AIModelScanPolicy.modelEnvironment
    ) -> [URL] {
        Store.allCases
            .filter { $0 != .looseWeights }
            .flatMap { roots(for: $0, home: home, environment: environment) }
    }

    /// Store roots that sit inside a folder the Large Files walk covers. The
    /// walk skips them, so a model there is one row and not a file per weight.
    /// A home folder that is a link is walked where it leads (#273), so a root
    /// counts by its real path too, such as `HF_HUB_CACHE` set to the real path
    /// of a moved Documents folder.
    ///
    /// The folders the user added for Large Files (#318) count too, so a model
    /// store moved to a drive the user added stays one row in AI Models.
    nonisolated static func rootsInsideLargeFileScan(
        home: URL,
        environment: [String: String] = AIModelScanPolicy.modelEnvironment,
        addedRoots: [URL]? = nil
    ) -> [URL] {
        let scanRoots = LargeFileScanPolicy.scanRoots(home: home)
        let added = addedRoots ?? ScanFolders.roots(home: home)
        let spelled = (scanRoots + added).map { $0.standardizedFileURL.path }
        let walked = (scanRoots.compactMap { LargeFileScanPolicy.walkedFolder(for: $0, home: home) } + added)
            .map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        // The store itself counts too: an added folder can be the store (#318 review).
        return allRoots(home: home, environment: environment).filter { root in
            if spelled.contains(where: { PathContainment.isSameOrInside(root.path, $0) }) { return true }
            let real = root.resolvingSymlinksInPath().standardizedFileURL.path
            return walked.contains { PathContainment.isSameOrInside(real, $0) }
        }
    }

    /// Whether `path` is `~/Library/Caches/huggingface` or inside it. The
    /// cache route (`DeletionSafetyPolicy.evaluate`) refuses these: the folder
    /// holds downloaded models that Large Files lists, never a cache.
    /// Compared without case, as APFS names are by default: a folder an app
    /// wrote as `HuggingFace` is the same folder.
    nonisolated static func isAppModelCachePath(_ path: String, home: String) -> Bool {
        let folder = "\(home)/Library/Caches/huggingface".lowercased()
        let path = path.lowercased()
        return PathContainment.isSameOrInside(path, folder)
    }

    // MARK: - Chrome

    /// A Chrome channel that keeps its own user data folder, and with it its
    /// own copy of the on-device model (#472).
    nonisolated enum ChromeChannel: String, CaseIterable, Sendable {
        case stable
        case beta
        case dev
        case canary

        /// The folder under `~/Library/Application Support/Google`. Also the
        /// row's location label: product names, not translated.
        nonisolated var folderName: String {
            switch self {
            case .stable: return "Chrome"
            case .beta: return "Chrome Beta"
            case .dev: return "Chrome Dev"
            case .canary: return "Chrome Canary"
            }
        }

        nonisolated var bundleIdentifier: String {
            switch self {
            case .stable: return "com.google.Chrome"
            case .beta: return "com.google.Chrome.beta"
            case .dev: return "com.google.Chrome.dev"
            case .canary: return "com.google.Chrome.canary"
            }
        }

        /// Whether any copy of this channel is running. Chrome reads the model
        /// while it runs and may be part way through downloading a new one, so
        /// the row is neither listed nor removed then.
        nonisolated static func isRunning(_ channel: ChromeChannel) -> Bool {
            !NSRunningApplication.runningApplications(withBundleIdentifier: channel.bundleIdentifier).isEmpty
        }
    }

    /// The folders Chrome installs Gemini Nano into, beside its profiles.
    /// `OptGuideOnDeviceModel` is the component updater's: one version folder
    /// (`2025.8.8.1141/`) with `weights.bin` and a few small files. Chrome 158
    /// still downloads into it (probed for #472), and its code also names
    /// `OptGuideManifestModel` with `weights/weights.bin`, not yet seen on
    /// disk. Neither holds anything of the user's. The manifest Chrome reads
    /// to decide what to fetch (`OptimizationGuideModelsManifest`) is a few
    /// KB and is left alone.
    nonisolated static let chromeModelFolderNames = ["OptGuideOnDeviceModel", "OptGuideManifestModel"]

    nonisolated static func chromeUserDataFolder(_ channel: ChromeChannel, home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Google", isDirectory: true)
            .appendingPathComponent(channel.folderName, isDirectory: true)
            .standardizedFileURL
    }

    nonisolated static func chromeModelFolders(_ channel: ChromeChannel, home: URL) -> [URL] {
        let userData = chromeUserDataFolder(channel, home: home)
        return chromeModelFolderNames.map { userData.appendingPathComponent($0, isDirectory: true) }
    }

    /// The Chrome gate. Inside a channel's user data folder, only that
    /// channel's model folders may go, each whole, and only while
    /// the channel is not running and no process has anything in the folder
    /// open. Never a file inside it, which would leave Chrome a broken model,
    /// and never anything else there: the profiles hold the user's history,
    /// passwords and extensions. Names are compared without case, as APFS
    /// compares them by default. When `lsof` can't be read, nothing goes.
    nonisolated static func isEligibleChromeModel(
        _ url: URL,
        isDirectory: Bool,
        channel: ChromeChannel,
        home: URL,
        isChromeRunning: (ChromeChannel) -> Bool,
        openFiles: OpenFileCheck.Lister
    ) -> Bool {
        let path = url.path.lowercased()
        guard isDirectory,
              chromeModelFolders(channel, home: home).contains(where: { $0.path.lowercased() == path })
        else { return false }
        guard !isChromeRunning(channel) else { return false }
        guard OpenFileCheck.check(folders: [url], lister: openFiles) == .free else { return false }
        // lsof can take seconds, so ask again: Chrome may have started meanwhile
        // without opening the model yet.
        return !isChromeRunning(channel)
    }

    // MARK: - Loose weights

    /// Where the sweep for unknown stores looks: the places Large Files never
    /// walks, where apps keep what they download. Documents and the other home
    /// folders are not here because the Large Files walk already covers them.
    nonisolated static func looseWeightRoots(home: URL) -> [URL] {
        [
            home.appendingPathComponent("Library/Caches", isDirectory: true),
            home.appendingPathComponent("Library/Application Support", isDirectory: true),
            home.appendingPathComponent(".cache", isDirectory: true)
        ].map(\.standardizedFileURL)
    }

    /// Below this, a weight file in an app folder is an asset the app ships
    /// with, not a model the user downloaded. Independent of the Large Files
    /// size filter, which can go down to 5 MB.
    nonisolated static let looseWeightSizeFloorBytes: Int64 = 100 * 1024 * 1024

    /// How deep the sweep goes under each root. Model folders sit a few levels
    /// down at most; a browser cache goes much deeper and holds nothing of
    /// interest.
    nonisolated static let looseWeightMaxDepth = 6

    /// Extensions of model weight files. `.bin` is not here on its own, because
    /// every kind of app writes `.bin`; see `isWeightFile`.
    nonisolated static let weightFileExtensions: Set<String> = [
        "gguf", "safetensors", "onnx", "pt", "pth", "ckpt", "tdict"
    ]

    /// Core ML models are folders. Each is one unit, sized and trashed whole.
    nonisolated static let weightBundleExtensions: Set<String> = ["mlmodelc", "mlpackage"]

    /// Whether a file name is model weights. Inside a known store any `.bin`
    /// counts, since the store holds nothing else. In the sweep a `.bin` must
    /// say `ggml` in its name, the way whisper.cpp and llama.cpp name theirs.
    nonisolated static func isWeightFile(named name: String, insideKnownStore: Bool) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        if weightFileExtensions.contains(ext) { return true }
        if ext == "bin" {
            return insideKnownStore || name.lowercased().contains("ggml")
        }
        return false
    }

    nonisolated static func isWeightBundle(named name: String) -> Bool {
        weightBundleExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// How many folder levels a store nests models under. Jan's
    /// `huggingface.co/<org>/<repo>/` and WhisperKit's
    /// `argmaxinc/whisperkit-coreml/<model>/` are the deepest known, at three.
    nonisolated static let folderStoreMaxDepth = 4

    /// Files that mark a Hugging Face model folder whose weights sit in
    /// subfolders: a diffusers pipeline (`unet/`, `text_encoder/`) or an ONNX
    /// export (`onnx/`). With one of these, the folder is the model.
    nonisolated static let modelFolderMarkers: Set<String> = ["config.json", "model_index.json"]

    /// Whether a folder inside a store is one model: a Core ML bundle, or a
    /// folder that directly holds weight files, Core ML bundles, or a model
    /// marker. A folder of only plain folders is a namespace, like LM Studio's
    /// publisher folder. Links count as neither file nor folder.
    nonisolated static func isModelFolder(_ url: URL) -> Bool {
        if isWeightBundle(named: url.lastPathComponent) { return true }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let children = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        return children.contains { child in
            guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true
            else { return false }
            let name = child.lastPathComponent
            if values.isRegularFile == true {
                return isWeightFile(named: name, insideKnownStore: true) || modelFolderMarkers.contains(name)
            }
            return values.isDirectory == true && isWeightBundle(named: name)
        }
    }

    /// Draw Things keeps most of a model's bytes in `<name>.ckpt-tensordata`
    /// beside `<name>.ckpt`. The pair is one model: listed, sized and trashed
    /// together, so trashing the row never leaves the big half behind.
    nonisolated static let weightCompanionSuffix = "-tensordata"

    nonisolated static func companion(ofWeightFile url: URL) -> URL? {
        guard url.pathExtension.lowercased() == "ckpt" else { return nil }
        return url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + weightCompanionSuffix, isDirectory: false)
    }

    nonisolated static func isWeightCompanion(named name: String) -> Bool {
        name.lowercased().hasSuffix(".ckpt" + weightCompanionSuffix)
    }

    /// Whether a store or sweep root can be read and trusted: it is a folder,
    /// and no part of its path is a link. A root that links elsewhere, such as
    /// `~/jan/models` to `~/Projects`, would make every folder behind it with a
    /// weight file in it look like a model.
    nonisolated static func isUsableRoot(_ root: URL) -> Bool {
        let path = root.standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return false }
        return !hasLinkInPath(root)
    }

    /// `resolvingSymlinksInPath` drops a leading `/private` it added, so a
    /// path under `/var` or `/tmp` with no link of its own compares equal.
    nonisolated static func hasLinkInPath(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().standardizedFileURL.path != url.standardizedFileURL.path
    }

    /// Folders the sweep never enters. Apple's own folders hold system data,
    /// never a downloaded model, and dependency folders belong to a project.
    nonisolated static func sweepSkipsDirectory(named name: String) -> Bool {
        if name.hasPrefix("com.apple.") { return true }
        if name.hasPrefix(".") { return true }
        if name == "node_modules" { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        return ext == "app" || ext == "bundle" || ext == "framework"
    }

    // MARK: - Deletion gate

    /// A path may be removed only if it is something a row stands for: an
    /// Ollama manifest or blob, a Hub model folder, a weight file or a folder
    /// of weights inside a store, a Chrome channel's model folder, or a loose
    /// weight file the sweep would list.
    /// The roots themselves are never deletable — emptying `~/.ollama/models`
    /// wholesale is not something a row should ever mean — and neither is
    /// anything else that happens to sit in a store, such as GPT4All's
    /// local-documents database beside its models.
    nonisolated static func isEligibleForDeletion(
        _ url: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = AIModelScanPolicy.modelEnvironment,
        looseWeightSizeFloor: Int64 = looseWeightSizeFloorBytes,
        isChromeRunning: (ChromeChannel) -> Bool = ChromeChannel.isRunning,
        openFiles: OpenFileCheck.Lister = OpenFileCheck.liveListing
    ) -> Bool {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return false }

        // No part of the path may be a link. The rules below match paths as
        // text, so a store root that links to `~/Projects`, or a link in a
        // sweep root that leads to another drive, would otherwise let the
        // real folder behind it pass as a model.
        guard !hasLinkInPath(standardized) else { return false }

        func isInside(_ root: URL) -> Bool { PathContainment.isInside(path, root.path) }

        // Chrome: anything in a channel's user data folder answers to the
        // Chrome gate alone, so no other rule here can reach a profile.
        for channel in ChromeChannel.allCases {
            let userData = chromeUserDataFolder(channel, home: home).path.lowercased()
            guard PathContainment.isSameOrInside(path.lowercased(), userData) else { continue }
            return isEligibleChromeModel(
                standardized,
                isDirectory: isDirectory.boolValue,
                channel: channel,
                home: home,
                isChromeRunning: isChromeRunning,
                openFiles: openFiles
            )
        }

        // Ollama: a manifest, or a blob the manifest names. Both are plain
        // files the scanner picked out of the store, and nothing else under
        // the root is: `OLLAMA_MODELS` can name a folder that holds more.
        // Anything else under the root is asked the other stores' rules, since
        // the root can be a folder that holds them, such as `~/.cache`.
        let ollama = ollamaRoot(home: home, environment: environment)
        if isInside(ollama), !isDirectory.boolValue {
            let manifests = ollama.appendingPathComponent("manifests", isDirectory: true).path
            let blobs = ollama.appendingPathComponent("blobs", isDirectory: true).path
            if PathContainment.isInside(path, manifests) { return true }
            if standardized.deletingLastPathComponent().path == blobs,
               standardized.lastPathComponent.hasPrefix("sha256-") {
                return true
            }
        }

        // The Hub: one `models--<org>--<name>` folder straight under the root.
        let hub = huggingFaceHubRoot(home: home, environment: environment)
        if isInside(hub) {
            return isDirectory.boolValue
                && standardized.deletingLastPathComponent().path == hub.path
                && standardized.lastPathComponent.hasPrefix("models--")
        }

        for store in Store.folderStores {
            for root in roots(for: store, home: home, environment: environment) where isInside(root) {
                return isStoreModel(standardized, isDirectory: isDirectory.boolValue, root: root)
            }
        }
        return isEligibleLooseWeight(standardized, home: home, sizeFloor: looseWeightSizeFloor)
    }

    /// What `AIModelScanner.folderModels` lists, by the same rules: a weight
    /// file (with its companion) straight under the root, or the first model
    /// folder on the way down, no deeper than `folderStoreMaxDepth`. A file or
    /// folder inside a model is part of that row, never a row of its own, so
    /// it can't be trashed alone and leave the model broken.
    nonisolated static func isStoreModel(_ url: URL, isDirectory: Bool, root: URL) -> Bool {
        let relative = url.path.dropFirst(root.path.count + 1).split(separator: "/").map(String.init)
        guard !relative.isEmpty, !relative.contains(where: { $0.hasPrefix(".") }) else { return false }
        let name = url.lastPathComponent
        guard isDirectory else {
            return relative.count == 1
                && (isWeightFile(named: name, insideKnownStore: true) || isWeightCompanion(named: name))
        }
        guard relative.count <= folderStoreMaxDepth, isModelFolder(url) else { return false }
        var ancestor = root
        for part in relative.dropLast() {
            ancestor.appendPathComponent(part, isDirectory: true)
            if isModelFolder(ancestor) { return false }
        }
        return true
    }

    /// The sweep's gate, applied again at delete time with the sweep's own
    /// rules: strictly inside a sweep root, nothing hidden, never in a folder
    /// or package the sweep skips, no deeper than it goes, a weight file or
    /// Core ML bundle, and over the size floor by allocated size. A row that
    /// passed the scan passes this; a path that never could be a row does not.
    nonisolated static func isEligibleLooseWeight(
        _ url: URL,
        home: URL,
        sizeFloor: Int64 = looseWeightSizeFloorBytes
    ) -> Bool {
        let path = url.path
        guard let root = looseWeightRoots(home: home).first(where: { PathContainment.isInside(path, $0.path) })
        else { return false }

        let relative = path.dropFirst(root.path.count + 1).split(separator: "/").map(String.init)
        guard !relative.contains(where: { $0.hasPrefix(".") }) else { return false }
        if relative.dropLast().contains(where: { sweepSkipsDirectory(named: $0) }) { return false }

        // The sweep never enters a package, so nothing inside one is a row.
        var ancestor = root
        for part in relative.dropLast() {
            ancestor.appendPathComponent(part, isDirectory: true)
            if (try? ancestor.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return false }
        }

        let name = url.lastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return false }

        // The sweep stops entering folders at `looseWeightMaxDepth`, so a file
        // can sit at that depth but a bundle only one above it.
        let bytes: Int64
        if isDirectory.boolValue {
            guard isWeightBundle(named: name), relative.count < looseWeightMaxDepth else { return false }
            bytes = FolderSizing.walkedSize(at: url, skipsPackages: false).bytes
        } else {
            guard isWeightFile(named: name, insideKnownStore: false), relative.count <= looseWeightMaxDepth,
                  let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            else { return false }
            bytes = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return bytes >= sizeFloor
    }

    private nonisolated static func expanded(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }
}
