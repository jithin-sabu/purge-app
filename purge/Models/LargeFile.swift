import Foundation
import SwiftUI

nonisolated enum LargeFileCategory: String, CaseIterable, Identifiable, Hashable {
    case video
    case audio
    case image
    case pdf
    case archive
    case document
    case aiModel
    case virtualMachine
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .video: return String(localized: "Videos")
        case .audio: return String(localized: "Audio")
        case .image: return String(localized: "Images")
        case .pdf: return String(localized: "PDFs")
        case .archive: return String(localized: "Archives")
        case .document: return String(localized: "Documents")
        case .aiModel: return String(localized: "AI Models")
        case .virtualMachine: return String(localized: "Virtual Machines")
        case .other: return String(localized: "Other")
        }
    }

    var symbolName: String {
        switch self {
        case .video: return "film"
        case .audio: return "music.note"
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .archive: return "archivebox"
        case .document: return "doc.text"
        case .aiModel: return "cpu"
        case .virtualMachine: return "desktopcomputer"
        case .other: return "doc"
        }
    }

    static func category(forExtension ext: String) -> LargeFileCategory {
        switch ext.lowercased() {
        case "mov", "mp4", "m4v", "avi", "mkv", "wmv", "flv", "webm", "mpg", "mpeg", "hevc", "prores":
            return .video
        case "mp3", "wav", "aac", "flac", "m4a", "aiff", "aif", "ogg", "wma":
            return .audio
        case "jpg", "jpeg", "png", "gif", "tiff", "tif", "bmp", "heic", "heif", "raw", "psd", "webp", "svg":
            return .image
        case "pdf":
            return .pdf
        case "zip", "rar", "7z", "tar", "gz", "bz2", "dmg", "pkg", "mpkg", "iso", "xip", "ipsw":
            return .archive
        case "doc", "docx", "pages", "xls", "xlsx", "numbers", "ppt", "pptx", "key", "txt", "rtf", "csv", "epub":
            return .document
        case "gguf", "safetensors", "onnx", "pt", "pth", "ckpt", "tdict", "mlmodelc", "mlpackage":
            return .aiModel
        default:
            return VirtualMachineApp(bundleExtension: ext) == nil ? .other : .virtualMachine
        }
    }
}

/// The app that owns a virtual machine. Parallels, UTM and VMware Fusion keep
/// each VM in a bundle and their own list of VMs, so a VM trashed behind their
/// back stays listed there as missing. VirtualBox and Tart keep each VM in a
/// plain folder, which `LargeFileScanPolicy.folderVirtualMachine` recognises
/// by where it is and what it holds (#475).
nonisolated enum VirtualMachineApp: String, CaseIterable, Hashable, Sendable {
    case parallels
    case utm
    case vmwareFusion
    case virtualBox
    case tart

    init?(bundleExtension ext: String) {
        let ext = ext.lowercased()
        guard let app = Self.allCases.first(where: { $0.bundleExtension == ext }) else { return nil }
        self = app
    }

    /// Nil for an app whose VMs are plain folders. Such a folder is never a
    /// VM by its name alone.
    var bundleExtension: String? {
        switch self {
        case .parallels: return "pvm"
        case .utm: return "utm"
        case .vmwareFusion: return "vmwarevm"
        case .virtualBox, .tart: return nil
        }
    }

    /// Product names, not translated.
    var displayName: String {
        switch self {
        case .parallels: return "Parallels Desktop"
        case .utm: return "UTM"
        case .vmwareFusion: return "VMware Fusion"
        case .virtualBox: return "VirtualBox"
        case .tart: return "Tart"
        }
    }

    /// The app that, while open, may be running any of its VMs. Nil for Tart,
    /// a command-line tool: a Tart VM in use is found by its open files.
    var bundleID: String? {
        switch self {
        case .parallels: return "com.parallels.desktop.console"
        case .utm: return "com.utmapp.UTM"
        case .vmwareFusion: return "com.vmware.fusion"
        case .virtualBox: return "org.virtualbox.app.VirtualBox"
        case .tart: return nil
        }
    }
}

/// What a Large Files row is, when its size alone doesn't say. A 25 GB `.ipsw`
/// reads as an unknown blob without a label, and people hesitate to act on it.
nonisolated enum LargeFileKind: Hashable, Sendable {
    case restoreImage
    /// `appInstalled` is looked up once per scan, never while drawing a row.
    case virtualMachine(VirtualMachineApp, appInstalled: Bool)
    case unfinishedDownload
    /// A downloaded AI model and the store it came from. The explanation says
    /// what the owning app will think once the row is trashed (#157).
    case aiModel(AIModelScanPolicy.Store)

    /// VM bundles are one item: listed and trashed whole, never walked. A file
    /// inside a VM is part of a disk, and trashing it alone breaks the VM.
    /// Safari's `.download` bundle is one item too, but only where Safari puts
    /// it, so `LargeFileScanPolicy.isSafariDownloadBundle` decides that by
    /// location, not by extension.
    static let virtualMachineExtensions: Set<String> = Set(VirtualMachineApp.allCases.compactMap(\.bundleExtension))

    /// VM kinds come back with `appInstalled: false`. The scanner fills it in.
    static func kind(forExtension ext: String) -> LargeFileKind? {
        let ext = ext.lowercased()
        if ext == "ipsw" { return .restoreImage }
        if let app = VirtualMachineApp(bundleExtension: ext) {
            return .virtualMachine(app, appInstalled: false)
        }
        if DeletionSafetyPolicy.unfinishedDownloadExtensions.contains(ext) { return .unfinishedDownload }
        return nil
    }

    var badgeText: String {
        switch self {
        case .restoreImage:
            return String(localized: "Restore image")
        case .virtualMachine(let app, _):
            return String(localized: "Virtual machine · \(app.displayName)")
        case .unfinishedDownload:
            return String(localized: "Unfinished download")
        case .aiModel:
            return String(localized: "AI model")
        }
    }

    var explanation: String {
        switch self {
        case .restoreImage:
            return String(localized: "macOS restore image. Only needed to set up a Mac, device or virtual machine. Safe to remove once setup is done.")
        case .virtualMachine(let app, let appInstalled):
            // Tart's list is the folders in `~/.tart/vms`, and `tart delete`
            // only removes the folder, so the Trash keeps its list right
            // whether or not Tart is installed (probe for #475).
            if app == .tart {
                return String(localized: "Virtual machine. Everything inside it goes with it. Tart lists only the virtual machines in its folder, so moving it to the Trash keeps that list right, as tart delete does.")
            }
            guard appInstalled else {
                return String(localized: "Virtual machine. Everything inside it goes with it.")
            }
            // Whole sentences per app, so each one translates as a unit.
            switch app {
            case .parallels:
                return String(localized: "Virtual machine. Everything inside it goes with it. Remove it in Parallels Desktop so the app's list of virtual machines stays right.")
            case .utm:
                return String(localized: "Virtual machine. Everything inside it goes with it. Remove it in UTM so the app's list of virtual machines stays right.")
            case .vmwareFusion:
                return String(localized: "Virtual machine. Everything inside it goes with it. Remove it in VMware Fusion so the app's list of virtual machines stays right.")
            case .virtualBox:
                return String(localized: "Virtual machine. Everything inside it goes with it. Remove it in VirtualBox so the app's list of virtual machines stays right.")
            case .tart:
                return String(localized: "Virtual machine. Everything inside it goes with it. Tart lists only the virtual machines in its folder, so moving it to the Trash keeps that list right, as tart delete does.")
            }
        case .unfinishedDownload:
            return String(localized: "Unfinished download. It can't be opened as it is. Remove it unless the download is still running.")
        case .aiModel(let store):
            return store.explanation
        }
    }
}

nonisolated struct LargeFile: Identifiable, Hashable {
    let path: URL
    let sizeBytes: Int64
    /// Most recent of last-accessed and last-modified. The file's last touched time.
    let lastUsed: Date
    let category: LargeFileCategory
    var isSelected: Bool = false

    /// Set when the file name on disk isn't what the user calls the thing. An
    /// Ollama model lives at `manifests/registry.ollama.ai/library/gemma4/latest`
    /// but the user knows it as `gemma4:latest`.
    let displayNameOverride: String?

    /// Shown instead of a directory path for rows whose real location is an
    /// implementation detail — "Ollama" reads better than `~/.ollama/models/…`.
    let sourceLabel: String?

    /// Every path that must be removed for this row to be gone. Ordinary files
    /// own exactly one; an AI model spans a manifest plus the blobs it alone
    /// references.
    let componentPaths: [URL]

    /// The measured size of each component that is a folder, keyed by its
    /// standardized path. The delete engine sizes a file part itself but books
    /// 0 for a folder, so a row made of several folders (Chrome's two model
    /// folders, #472) passes these on. Empty for every other row.
    let componentFolderSizes: [String: Int64]

    /// True when this file is an iCloud item (`isUbiquitousItem`). Trashing it
    /// removes the file from the user's other devices as well. Defaults to false
    /// so rows that never asked (AI models, and every existing call site) stay
    /// unbadged.
    let syncsWithICloud: Bool

    /// False for a file found in iCloud Drive's own folder: Large Files offers
    /// those for Remove Download only (#106). The delete gate refuses them too.
    let canMoveToTrash: Bool

    /// True when, at scan time, the file passed every `ICloudDownloadPolicy`
    /// check. A hint for the buttons and the sheet only: the remover checks
    /// again, from disk, right before it acts.
    let canRemoveDownload: Bool

    /// What the row is when its size alone doesn't say: a restore image, a
    /// virtual machine, an unfinished download. Nil for everything else.
    let kind: LargeFileKind?

    /// A disk image or package in Downloads or on the Desktop, listed under the
    /// Installers chip (#592). Set by the scanner, which knows the folders.
    let isInstaller: Bool

    /// An installer smaller than the size filter the scan ran under. Only the
    /// Installers chip lists it. All, the categories, Duplicates, the Overview
    /// and the saved scan record leave it out, so what they count is still
    /// what the size filter says.
    let isBelowSizeFilter: Bool

    /// Stored (not computed) so identity checks in row bindings, sorting, and list
    /// animations don't re-standardize the URL on every access — the repeated cost
    /// made selection feel delayed compared to App Caches.
    let id: String

    /// Everything a search query is matched against, joined once at init for the
    /// same reason `id` is stored: it's read for every row on every keystroke, so
    /// rebuilding it per access would re-walk the URL hundreds of times a character.
    ///
    /// Holds the display name, the raw parent path, the `sourceLabel` when there
    /// is one, and the kind's badge ("Virtual machine") when there is one — so a
    /// query finds a row by what it's called, what it is, *or* where it lives. The
    /// path and label differ for labelled rows: an Ollama model shows "Ollama" but sits in
    /// `~/.ollama/models`, and both should be findable. Uses the raw path rather than
    /// `locationLabel`, which matches the same words anyway ("Downloads" hits either
    /// form) — only the `~` prefix differs, which nobody searches for.
    let searchHaystack: String

    /// The folder the row shows, or the `sourceLabel` in its place, with iCloud
    /// Drive's own folder named as Finder names it (#106). Stored for the same
    /// reason as `id`: working it out stats the disk, and the list read it twice
    /// per row on every render (#190).
    let locationLabel: String

    init(
        path: URL,
        sizeBytes: Int64,
        lastUsed: Date,
        category: LargeFileCategory,
        isSelected: Bool = false,
        displayNameOverride: String? = nil,
        sourceLabel: String? = nil,
        componentPaths: [URL]? = nil,
        componentFolderSizes: [URL: Int64] = [:],
        syncsWithICloud: Bool = false,
        canMoveToTrash: Bool = true,
        canRemoveDownload: Bool = false,
        kind: LargeFileKind? = nil,
        isInstaller: Bool = false,
        isBelowSizeFilter: Bool = false
    ) {
        self.path = path
        self.sizeBytes = sizeBytes
        self.lastUsed = lastUsed
        self.category = category
        self.isSelected = isSelected
        self.displayNameOverride = displayNameOverride
        self.sourceLabel = sourceLabel
        self.componentPaths = (componentPaths ?? [path]).map(\.standardizedFileURL)
        self.componentFolderSizes = Dictionary(
            componentFolderSizes.map { ($0.key.standardizedFileURL.path, $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        self.syncsWithICloud = syncsWithICloud
        self.canMoveToTrash = canMoveToTrash
        self.canRemoveDownload = canRemoveDownload
        self.isInstaller = isInstaller
        self.isBelowSizeFilter = isBelowSizeFilter
        let kind = kind ?? LargeFileKind.kind(forExtension: path.pathExtension)
        self.kind = kind
        let standardized = path.standardizedFileURL
        self.id = standardized.path
        self.searchHaystack = [
            displayNameOverride ?? path.lastPathComponent,
            standardized.deletingLastPathComponent().path,
            sourceLabel,
            kind?.badgeText,
        ]
        .compactMap { $0 }
        .joined(separator: "\n")
        let folder = path.deletingLastPathComponent()
        self.locationLabel = sourceLabel
            ?? Self.iCloudDriveLocation(for: folder)
            ?? displayDirectoryPath(for: folder)
    }

    /// Whether this row should stay visible for `query`. Whitespace splits the query
    /// into terms that must *all* match somewhere in `searchHaystack`, so "wedding
    /// mov" finds the file regardless of what sits between the two words — matching
    /// the whole string verbatim would find nothing. An all-whitespace or empty query
    /// matches everything, so callers don't special-case the unfiltered list.
    ///
    /// Case- and diacritic-insensitive: someone typing "resume" should still find
    /// `Résumé.pdf`.
    func matches(searchQuery query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        return terms.allSatisfy { term in
            searchHaystack.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
    /// Whether this row may leave the list, given the paths a delete run
    /// actually removed. Multi-part rows survive a partial delete: a model whose
    /// manifest trashed but whose blobs didn't still occupies the disk.
    func isFullyRemoved(byDeleting deletedPaths: Set<String>) -> Bool {
        componentPaths.allSatisfy { deletedPaths.contains($0.path) }
    }

    /// Whether a delete run cleared this row: it removed at least one component,
    /// and every other one is gone too, removed now or already missing. A retry
    /// after a partial delete reports only what it moved, since a part that went
    /// to the Trash the first time is skipped as missing, so the row must still
    /// clear then.
    func isCleared(
        byDeleting deletedPaths: Set<String>,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Bool {
        componentPaths.contains { deletedPaths.contains($0.path) }
            && componentPaths.allSatisfy { deletedPaths.contains($0.path) || !fileExists($0.path) }
    }

    /// Copy for the trash confirmation when `syncedCount` of the `totalCount`
    /// files being trashed also live on the user's other devices. Nothing to say
    /// when none do. The sheet already says the Trash gives them back.
    static func iCloudDeletionWarning(syncedCount: Int, totalCount: Int) -> String? {
        guard syncedCount >= 1 else { return nil }
        // Whole sentences, not a shared tail, so each one translates as a unit.
        if totalCount == 1 {
            return String(localized: "This file syncs with iCloud, so it also leaves your other devices.")
        }
        if syncedCount >= totalCount {
            return String(localized: "All \(totalCount) files sync with iCloud, so they also leave your other devices.")
        }
        if syncedCount == 1 {
            return String(localized: "1 of these files syncs with iCloud, so it also leaves your other devices.")
        }
        return String(localized: "\(syncedCount) of these files sync with iCloud, so they also leave your other devices.")
    }

    var displayName: String { displayNameOverride ?? path.lastPathComponent }
    var formattedSize: String { formatBytes(sizeBytes) }

    /// Whether Move to… offers this row (#434): one plain file the Trash can
    /// take. Not an AI model (a manifest plus blobs its app expects in place),
    /// a virtual machine (its app keeps a list of them), or an unfinished
    /// download. A hint for the buttons only: the mover checks the file again,
    /// from disk, before it copies anything.
    var canMoveToAnotherDrive: Bool {
        guard canMoveToTrash, sourceLabel == nil, componentPaths.count == 1, componentPaths[0].path == id else {
            return false
        }
        switch kind {
        case nil, .restoreImage?:
            return true
        case .virtualMachine?, .unfinishedDownload?, .aiModel?:
            return false
        }
    }
    /// "iCloud Drive/Projects" for a folder inside iCloud Drive's own folder,
    /// which Finder shows as iCloud Drive. Nil anywhere else.
    static func iCloudDriveLocation(
        for folder: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let root = LargeFileScanPolicy.iCloudDriveRoot(home: home).standardizedFileURL.path
        let path = folder.standardizedFileURL.path
        if path == root { return String(localized: "iCloud Drive") }
        guard PathContainment.isInside(path, root) else { return nil }
        return String(localized: "iCloud Drive") + "/" + path.dropFirst(root.count + 1)
    }
}

/// The chip filter over the Large Files list, shared by `LargeFilesView` (which
/// draws the list) and `ContentView` (which draws the "N files · X GB to review"
/// page header outside it). Both must narrow the rows identically or the header
/// advertises a different list than the one on screen — a drift that has already
/// happened once and is exactly what this type exists to prevent.
///
/// Duplicates is a pseudo-category rather than a `LargeFileCategory` case: a
/// duplicate cuts across every category, and reusing the one filter value keeps
/// the chips single-select without a second piece of state.
///
/// iCloud is the same kind of pseudo-category (#106): the synced files that also
/// use space here, where Keep Only in iCloud lives. It cuts across every
/// category too.
///
/// Installers is one more (#592), with a size filter of its own: it lists the
/// installers in Downloads and on the Desktop at any size, and no other chip
/// shows one that is under the main size filter.
nonisolated enum LargeFileCategoryFilter {
    static let all = "all"
    static let duplicates = "duplicates"
    static let iCloud = "icloud"
    static let installers = "installers"

    /// The chip the list filters on and lights: the one the user picked while
    /// it is drawn, All otherwise.
    ///
    /// A chip is drawn only while the rows hold something under it. When they
    /// stop holding anything, because a rescan found none, or the user trashed
    /// or excluded the last of them, the picked chip goes away. Filtering on it
    /// anyway left an empty list with no chip lit, which read as "no large
    /// files on this Mac" (#277). A value no chip uses, such as one saved by an
    /// older version, falls back the same way.
    static func activeRawValue(rawValue: String, files: [LargeFile], duplicates index: DuplicateIndex) -> String {
        switch rawValue {
        case all:
            return all
        case Self.duplicates:
            return isDuplicatesActive(rawValue: rawValue, duplicates: index) ? rawValue : all
        case Self.iCloud:
            return isICloudActive(rawValue: rawValue, files: files) ? rawValue : all
        case Self.installers:
            return isInstallersActive(rawValue: rawValue, files: files) ? rawValue : all
        default:
            return files.contains(where: { !$0.isBelowSizeFilter && $0.category.rawValue == rawValue }) ? rawValue : all
        }
    }

    private static func includes(
        _ file: LargeFile, rawValue: String, duplicates index: DuplicateIndex, installerMinBytes: Int64
    ) -> Bool {
        if rawValue == installers {
            return file.isInstaller && file.sizeBytes >= installerMinBytes
        }
        guard !file.isBelowSizeFilter else { return false }
        switch rawValue {
        case all:
            return true
        case Self.duplicates:
            return index.groupIDByFileID[file.id] != nil
        case Self.iCloud:
            return file.canRemoveDownload
        default:
            return file.category.rawValue == rawValue
        }
    }

    static func isDuplicatesActive(rawValue: String, duplicates index: DuplicateIndex) -> Bool {
        rawValue == duplicates && !index.isEmpty
    }

    /// The iCloud chip is on and still has files under it. Once the last one
    /// has been kept only in iCloud the chip goes away, and the list falls back
    /// to All rather than sitting empty under a chip that is no longer there.
    static func isICloudActive(rawValue: String, files: [LargeFile]) -> Bool {
        rawValue == iCloud && files.contains { $0.canRemoveDownload && !$0.isBelowSizeFilter }
    }

    /// The Installers chip is on and the scan found an installer of any size.
    /// Its own size filter does not count here: raising it past every installer
    /// must leave the chip and its size menu up, so it can be lowered again.
    static func isInstallersActive(rawValue: String, files: [LargeFile]) -> Bool {
        rawValue == installers && files.contains(where: \.isInstaller)
    }

    /// One duplicate group's rows, as indices into the array they came from.
    struct Section {
        let groupID: String
        let group: DuplicateGroup
        let memberIndices: [Int]

        /// What the card actually renders. Derived from `memberIndices` rather
        /// than `group.copyCount` so the header can never claim more copies than
        /// there are rows beneath it — the two come apart if a row leaves the list
        /// before the index is pruned.
        var displayedCopyCount: Int { memberIndices.count }

        /// How many copies here are *removable* — every rendered copy but the one
        /// worth keeping. This is what the Duplicates chip counts: counting all
        /// copies would include the keeper and overstate the redundancy, the same
        /// way `group.reclaimableBytes` excludes one copy from the space it
        /// promises. Derived from the rendered rows so it can never exceed them.
        var displayedReclaimableCount: Int { max(displayedCopyCount - 1, 0) }

        /// Space freed by keeping one of the rendered copies. Ordering the list
        /// reads this rather than `group.reclaimableBytes` for the same reason:
        /// groups must sort by the number the header shows.
        var displayedReclaimableBytes: Int64 {
            Int64(max(displayedCopyCount - 1, 0)) * group.sizeBytes
        }
    }

    /// The duplicate groups the list should draw, ordered most-reclaimable first,
    /// members in path order.
    ///
    /// A search query is matched against the *group*, not each copy: the point of
    /// a group is to show every copy of a thing at once, and a box that hid one of
    /// them because its filename didn't contain the query would misrepresent what
    /// is on disk. Searching "wedding" surfaces the whole set even if one copy is
    /// called `IMG_4021.mov`.
    static func duplicateSections(
        in files: [LargeFile],
        query: String,
        duplicates index: DuplicateIndex
    ) -> [Section] {
        guard !index.isEmpty else { return [] }

        var indicesByFileID: [String: Int] = [:]
        indicesByFileID.reserveCapacity(files.count)
        for i in files.indices where index.groupIDByFileID[files[i].id] != nil {
            indicesByFileID[files[i].id] = i
        }

        return index.groups.compactMap { group in
            let members = group.fileIDs.compactMap { indicesByFileID[$0] }
            // A group whose copies have since been deleted is no longer a group.
            guard members.count > 1 else { return nil }
            guard members.contains(where: { files[$0].matches(searchQuery: query) }) else { return nil }
            return Section(groupID: group.id, group: group, memberIndices: members)
        }
    }

    /// Indices of the rows the list shows. Ordered when the Duplicates filter is
    /// active (copies laid out group by group); source order otherwise, leaving
    /// the caller's sort menu to arrange them.
    ///
    /// Shared by `LargeFilesView` and by the page header `ContentView` draws
    /// outside it, so the two cannot disagree about what is on screen. Filters
    /// on `activeRawValue`, so a chip that is no longer drawn shows everything.
    /// `installerMinBytes` is the Installers chip's own size filter and applies
    /// to no other chip.
    static func visibleIndices(
        in files: [LargeFile],
        rawValue: String,
        query: String,
        duplicates index: DuplicateIndex,
        installerMinBytes: Int64 = 0
    ) -> [Int] {
        if isDuplicatesActive(rawValue: rawValue, duplicates: index) {
            return duplicateSections(in: files, query: query, duplicates: index)
                .flatMap(\.memberIndices)
        }
        let rawValue = activeRawValue(rawValue: rawValue, files: files, duplicates: index)
        return files.indices.filter { i in
            includes(files[i], rawValue: rawValue, duplicates: index, installerMinBytes: installerMinBytes)
                && files[i].matches(searchQuery: query)
        }
    }
}

enum LargeFileSizeThreshold: Int, CaseIterable, Identifiable {
    case mb5 = 5
    case mb50 = 50
    case mb100 = 100
    case mb250 = 250
    case mb500 = 500
    case gb1 = 1024

    static let userDefaultsKey = "filter.largeFiles.size"
    static let defaultOption: LargeFileSizeThreshold = .mb100

    var id: Int { rawValue }
    var bytes: Int64 { Int64(rawValue) * 1024 * 1024 }

    var label: String {
        switch self {
        case .mb5: return String(localized: "5 MB")
        case .mb50: return String(localized: "50 MB")
        case .mb100: return String(localized: "100 MB")
        case .mb250: return String(localized: "250 MB")
        case .mb500: return String(localized: "500 MB")
        case .gb1: return String(localized: "1 GB")
        }
    }

    var menuButtonLabel: String {
        String(localized: "Larger than \(label)")
    }

    static func current(userDefaults: UserDefaults = .standard) -> LargeFileSizeThreshold {
        LargeFileSizeThreshold(rawValue: userDefaults.integer(forKey: userDefaultsKey)) ?? defaultOption
    }
}

/// The Installers chip's own size filter (#592). It starts at Any size, since a
/// 10 MB installer is as useless as a 1 GB one once its app is installed. It
/// narrows rows the scan already found, so changing it never scans again.
enum LargeFileInstallerSize: Int, CaseIterable, Identifiable {
    case any = 0
    case mb5 = 5
    case mb50 = 50
    case mb100 = 100
    case mb250 = 250
    case mb500 = 500
    case gb1 = 1024

    static let userDefaultsKey = "filter.largeFiles.installerSize"

    var id: Int { rawValue }

    /// The main filter's step of the same size, which has the figure and the
    /// words for it. Nil for Any size.
    private var threshold: LargeFileSizeThreshold? { LargeFileSizeThreshold(rawValue: rawValue) }

    var bytes: Int64 { threshold?.bytes ?? 0 }
    var label: String { threshold?.label ?? String(localized: "Any size") }
    var menuButtonLabel: String { threshold?.menuButtonLabel ?? String(localized: "Any size") }

    static func current(userDefaults: UserDefaults = .standard) -> LargeFileInstallerSize {
        LargeFileInstallerSize(rawValue: userDefaults.integer(forKey: userDefaultsKey)) ?? .any
    }
}

enum LargeFileAgeThreshold: Int, CaseIterable, Identifiable {
    case anyTime = 0
    case oneMonth = 30
    case months3 = 90
    case months6 = 180
    case year1 = 365

    static let userDefaultsKey = "filter.largeFiles.lastUsed"
    static let defaultOption: LargeFileAgeThreshold = .anyTime

    var id: Int { rawValue }
    var days: Int { rawValue }

    var label: String {
        switch self {
        case .anyTime: return String(localized: "Any time")
        case .oneMonth: return String(localized: "Over 1 month ago")
        case .months3: return String(localized: "Over 3 months ago")
        case .months6: return String(localized: "Over 6 months ago")
        case .year1: return String(localized: "Over 1 year ago")
        }
    }

    var menuButtonLabel: String {
        String(localized: "Last used: \(label)")
    }

    /// The span the Overview row names after its count: "12 files over 1 GB not
    /// used in a year". Nil for Any time, which adds nothing to the line (#279).
    var rowSpan: String? {
        switch self {
        case .anyTime: return nil
        case .oneMonth: return String(localized: "a month")
        case .months3: return String(localized: "3 months")
        case .months6: return String(localized: "6 months")
        case .year1: return String(localized: "a year")
        }
    }

    static func current(userDefaults: UserDefaults = .standard) -> LargeFileAgeThreshold {
        LargeFileAgeThreshold(rawValue: userDefaults.integer(forKey: userDefaultsKey)) ?? defaultOption
    }

    nonisolated static func currentThresholdDays(userDefaults: UserDefaults = .standard) -> Int {
        let raw = userDefaults.integer(forKey: userDefaultsKey)
        if raw == anyTime.rawValue {
            return anyTime.rawValue
        }
        return LargeFileAgeThreshold(rawValue: raw)?.rawValue ?? defaultOption.rawValue
    }
}

/// The two filters a Large Files scan ran under. Saved with the scan's record so
/// a figure from an earlier launch is shown only while the filters still match
/// it; a count taken at 100 MB says nothing about a 1 GB filter (#279).
nonisolated struct LargeFileFilterSnapshot: Codable, Equatable, Sendable {
    var sizeMB: Int
    var ageDays: Int

    init(sizeMB: Int, ageDays: Int) {
        self.sizeMB = sizeMB
        self.ageDays = ageDays
    }

    init(size: LargeFileSizeThreshold, age: LargeFileAgeThreshold) {
        self.init(sizeMB: size.rawValue, ageDays: age.rawValue)
    }

    var size: LargeFileSizeThreshold { LargeFileSizeThreshold(rawValue: sizeMB) ?? .defaultOption }
    var age: LargeFileAgeThreshold { LargeFileAgeThreshold(rawValue: ageDays) ?? .defaultOption }

    static func current(userDefaults: UserDefaults = .standard) -> LargeFileFilterSnapshot {
        LargeFileFilterSnapshot(
            size: LargeFileSizeThreshold.current(userDefaults: userDefaults),
            age: LargeFileAgeThreshold.current(userDefaults: userDefaults)
        )
    }
}

enum LargeFileFilterDefaults {
    private static let legacySizeKey = "largeFiles.minSizeMB"
    /// Where versions before #277 saved the chip. The chip is no longer saved:
    /// every launch starts on All (`PurgeStore.largeFileCategoryFilter`).
    static let legacyCategoryKey = "filter.largeFiles"

    /// Drops the chip an older version saved. The app calls this at launch only
    /// outside the test host, which shares the real user's defaults.
    static func removeLegacyCategory(userDefaults: UserDefaults = .standard) {
        userDefaults.removeObject(forKey: legacyCategoryKey)
    }

    static func register(userDefaults: UserDefaults = .standard) {
        if userDefaults.object(forKey: LargeFileSizeThreshold.userDefaultsKey) == nil,
           userDefaults.object(forKey: legacySizeKey) != nil {
            let legacySize = userDefaults.integer(forKey: legacySizeKey)
            if LargeFileSizeThreshold(rawValue: legacySize) != nil {
                userDefaults.set(legacySize, forKey: LargeFileSizeThreshold.userDefaultsKey)
            }
        }

        userDefaults.register(defaults: [
            LargeFileSizeThreshold.userDefaultsKey: LargeFileSizeThreshold.defaultOption.rawValue,
            LargeFileAgeThreshold.userDefaultsKey: LargeFileAgeThreshold.defaultOption.rawValue,
        ])
    }
}
