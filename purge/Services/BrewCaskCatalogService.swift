import Foundation

/// Loads and indexes the Homebrew Cask catalog, prioritizing the local JWS
/// payload cache so refreshes make zero network calls when Homebrew is present.
/// Only fetches `formulae.brew.sh/api/cask.json` on explicit App Updates refreshes.
nonisolated enum BrewCaskCatalogService {
    static let remoteCaskCatalogURL = URL(string: "https://formulae.brew.sh/api/cask.json")!

    static func defaultHomebrewAPICacheDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent("Library/Caches/Homebrew/api/internal", isDirectory: true)
    }

    static func defaultCacheFile() -> URL {
        AppSupportFolder.url()
            .appendingPathComponent("AppUpdate", isDirectory: true)
            .appendingPathComponent("cask-catalog.json", isDirectory: false)
    }

    static func loadCatalog(
        forceRemoteRefresh: Bool = false,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async -> [BrewCaskCatalogEntry] {
        guard !TestHost.isActive() else { return [] }
        if !forceRemoteRefresh {
            if let local = loadFromLocalHomebrewPayload(homeDirectory: homeDirectory), !local.isEmpty {
                return local
            }
            let cacheFile = defaultCacheFile()
            if let attrs = try? FileManager.default.attributesOfItem(atPath: cacheFile.path),
               let modified = attrs[.modificationDate] as? Date,
               Date().timeIntervalSince(modified) < 24 * 3600,
               let data = try? Data(contentsOf: cacheFile),
               let cached = try? parseRemoteCaskArrayJSON(data),
               !cached.isEmpty {
                return cached
            }
        }

        if let data = await fetchRemoteCaskCatalogData(),
           let parsed = try? parseRemoteCaskArrayJSON(data),
           !parsed.isEmpty {
            let cacheFile = defaultCacheFile()
            try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cacheFile, options: .atomic)
            return parsed
        }

        return loadFromLocalHomebrewPayload(homeDirectory: homeDirectory) ?? []
    }

    static func loadFromLocalHomebrewPayload(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [BrewCaskCatalogEntry]? {
        let dir = defaultHomebrewAPICacheDirectory(homeDirectory: homeDirectory)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let candidates = files
            .filter { $0.lastPathComponent.hasPrefix("packages.") && $0.lastPathComponent.hasSuffix(".jws.json.payload") }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }

        for file in candidates {
            if let entries = try? parseHomebrewPayloadFile(at: file), !entries.isEmpty {
                return entries
            }
        }
        return nil
    }

    static func parseHomebrewPayloadFile(at url: URL) throws -> [BrewCaskCatalogEntry] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let newlineByte: UInt8 = 0x0A
        let slice: Data
        if let first = data.firstIndex(of: newlineByte) {
            let next = data.index(after: first)
            let second = data[next...].firstIndex(of: newlineByte) ?? data.endIndex
            let line = data[next..<second]
            slice = line.isEmpty ? data : Data(line)
        } else {
            slice = data
        }
        return try parseHomebrewPayloadJSON(slice)
    }

    static func parseHomebrewPayloadJSON(_ data: Data) throws -> [BrewCaskCatalogEntry] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = root["casks"] as? [String: [String: Any]]
        else { return [] }

        var entries: [BrewCaskCatalogEntry] = []
        entries.reserveCapacity(casks.count)
        for (token, info) in casks {
            let names = info["names"] as? [String] ?? [token]
            let desc = info["desc"] as? String
            let homepage = info["homepage"] as? String
            let version = info["version"] as? String ?? ""
            let autoUpdates = info["auto_updates"] as? Bool ?? false
            let tap = info["tap_string"] as? String ?? "homebrew/cask"
            let extracted = extractRawArtifacts(info["raw_artifacts"])
            entries.append(BrewCaskCatalogEntry(
                token: token,
                names: names,
                desc: desc,
                homepage: homepage,
                version: version,
                autoUpdates: autoUpdates,
                tap: tap,
                appBundleNames: extracted.appNames,
                bundleIDs: extracted.bundleIDs
            ))
        }
        return entries.sorted { $0.token < $1.token }
    }

    static func parseRemoteCaskArrayJSON(_ data: Data) throws -> [BrewCaskCatalogEntry] {
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var entries: [BrewCaskCatalogEntry] = []
        entries.reserveCapacity(list.count)
        for cask in list {
            guard let token = cask["token"] as? String, !token.isEmpty else { continue }
            let names = cask["name"] as? [String] ?? [token]
            let desc = cask["desc"] as? String
            let homepage = cask["homepage"] as? String
            let version = cask["version"] as? String ?? ""
            let autoUpdates = cask["auto_updates"] as? Bool ?? false
            let tap = cask["tap"] as? String ?? "homebrew/cask"
            let extracted = AppUpdateCLIBridge.extractArtifactsFromBrewInfo(cask["artifacts"])
            entries.append(BrewCaskCatalogEntry(
                token: token,
                names: names,
                desc: desc,
                homepage: homepage,
                version: version,
                autoUpdates: autoUpdates,
                tap: tap,
                appBundleNames: extracted.appNames,
                bundleIDs: extracted.bundleIDs
            ))
        }
        return entries.sorted { $0.token < $1.token }
    }

    static func extractRawArtifacts(_ raw: Any?) -> (appNames: [String], bundleIDs: [String]) {
        guard let artifacts = raw as? [[Any]] else { return ([], []) }
        var apps: [String] = []
        var bundleIDs: [String] = []

        for entry in artifacts {
            guard let kind = entry.first as? String else { continue }
            let normalized = kind.hasPrefix(":") ? String(kind.dropFirst()) : kind
            switch normalized {
            case "app":
                if entry.count >= 2, let list = entry[1] as? [Any] {
                    for item in list {
                        if let name = item as? String, name.lowercased().hasSuffix(".app") {
                            apps.append((name as NSString).lastPathComponent)
                        }
                    }
                }
            case "uninstall":
                for element in entry.dropFirst() {
                    if let dict = element as? [String: Any] {
                        collectStrings(from: dict[":quit"] ?? dict["quit"], into: &bundleIDs)
                        collectStrings(from: dict[":signal"] ?? dict["signal"], into: &bundleIDs)
                    }
                }
            case "zap":
                for element in entry.dropFirst() {
                    if let dict = element as? [String: Any] {
                        collectBundleIDsFromTrash(dict[":trash"] ?? dict["trash"], into: &bundleIDs)
                    }
                }
            default:
                break
            }
        }
        return (uniquePreservingOrder(apps), uniquePreservingOrder(bundleIDs))
    }

    private static func fetchRemoteCaskCatalogData() async -> Data? {
        var request = URLRequest(url: remoteCaskCatalogURL)
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private static func collectStrings(from value: Any?, into target: inout [String]) {
        if let str = value as? String, !str.isEmpty {
            target.append(str)
        } else if let arr = value as? [Any] {
            for item in arr {
                if let str = item as? String, !str.isEmpty { target.append(str) }
            }
        }
    }

    private static func collectBundleIDsFromTrash(_ value: Any?, into target: inout [String]) {
        let items: [String]
        if let s = value as? String {
            items = [s]
        } else if let arr = value as? [Any] {
            items = arr.compactMap { $0 as? String }
        } else {
            return
        }
        for rawPath in items {
            let leaf = (rawPath as NSString).lastPathComponent
            if leaf.hasSuffix(".plist") {
                let candidate = String(leaf.dropLast(".plist".count))
                if candidate.contains(".") && !candidate.contains("*") && !candidate.contains("$(") {
                    target.append(candidate)
                }
            } else if leaf.hasSuffix(".savedState") {
                let candidate = String(leaf.dropLast(".savedState".count))
                if candidate.contains(".") && !candidate.contains("*") && !candidate.contains("$(") {
                    target.append(candidate)
                }
            }
        }
    }

    private static func uniquePreservingOrder(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        return list.filter { seen.insert($0).inserted }
    }
}

/// Fast index over Homebrew Cask entries for matching installed local apps.
nonisolated struct BrewCaskIndex: Sendable {
    let entries: [BrewCaskCatalogEntry]
    private let byToken: [String: BrewCaskCatalogEntry]
    private let byBundleID: [String: [BrewCaskCatalogEntry]]
    private let byAppFilename: [String: [BrewCaskCatalogEntry]]
    private let byNormalizedName: [String: [BrewCaskCatalogEntry]]

    init(entries: [BrewCaskCatalogEntry]) {
        self.entries = entries
        var tokenMap: [String: BrewCaskCatalogEntry] = [:]
        var bundleMap: [String: [BrewCaskCatalogEntry]] = [:]
        var appFileMap: [String: [BrewCaskCatalogEntry]] = [:]
        var nameMap: [String: [BrewCaskCatalogEntry]] = [:]

        for entry in entries {
            tokenMap[entry.token.lowercased()] = entry
            for bundleID in entry.bundleIDs {
                bundleMap[bundleID.lowercased(), default: []].append(entry)
            }
            for appName in entry.appBundleNames {
                appFileMap[appName.lowercased(), default: []].append(entry)
            }
            let tokenNorm = Self.normalizeIdentifier(entry.token)
            if tokenNorm.count >= 3 {
                nameMap[tokenNorm, default: []].append(entry)
            }
            for name in entry.names {
                let norm = Self.normalizeIdentifier(name)
                if norm.count >= 3 { nameMap[norm, default: []].append(entry) }
            }
        }
        self.byToken = tokenMap
        self.byBundleID = bundleMap
        self.byAppFilename = appFileMap
        self.byNormalizedName = nameMap
    }

    func entry(forToken token: String) -> BrewCaskCatalogEntry? {
        byToken[token.lowercased()]
    }

    func match(appName: String, bundleFilename: String, bundleID: String) -> BrewCaskMatch? {
        let wantsVariant = Self.appLooksLikeVariant(name: appName, bundleFilename: bundleFilename, bundleID: bundleID)

        if !bundleID.isEmpty && bundleID != "unknown",
           let candidates = byBundleID[bundleID.lowercased()],
           let best = pickBest(candidates, appName: appName, bundleFilename: bundleFilename, wantsVariant: wantsVariant) {
            return BrewCaskMatch(entry: best, confidence: .exactBundleID)
        }

        if let candidates = byAppFilename[bundleFilename.lowercased()],
           let best = pickBest(candidates, appName: appName, bundleFilename: bundleFilename, wantsVariant: wantsVariant) {
            return BrewCaskMatch(entry: best, confidence: .exactAppName)
        }

        let stemNorm = Self.normalizeIdentifier((bundleFilename as NSString).deletingPathExtension)
        let appNorm = Self.normalizeIdentifier(appName)
        var nameCandidates: [BrewCaskCatalogEntry] = []
        if stemNorm.count >= 3, let list = byNormalizedName[stemNorm] {
            nameCandidates.append(contentsOf: list)
        }
        if appNorm.count >= 3 && appNorm != stemNorm, let list = byNormalizedName[appNorm] {
            nameCandidates.append(contentsOf: list)
        }
        let appCasks = nameCandidates.filter { !$0.appBundleNames.isEmpty }
        if let best = pickBest(appCasks, appName: appName, bundleFilename: bundleFilename, wantsVariant: wantsVariant) {
            return BrewCaskMatch(entry: best, confidence: .nameMatch)
        }
        return nil
    }

    func search(query: String, limit: Int = 30) -> [BrewCaskCatalogEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            return Array(entries.filter { !$0.appBundleNames.isEmpty }.prefix(limit))
        }

        var scored: [(score: Int, entry: BrewCaskCatalogEntry)] = []
        for entry in entries where !entry.appBundleNames.isEmpty {
            let tokenLower = entry.token.lowercased()
            let namesLower = entry.names.map { $0.lowercased() }
            let appLower = entry.appBundleNames.map { $0.lowercased() }
            let descLower = (entry.desc ?? "").lowercased()

            var score = 0
            if tokenLower == trimmed { score = 100 }
            else if namesLower.contains(trimmed) || appLower.contains("\(trimmed).app") { score = 92 }
            else if tokenLower.hasPrefix(trimmed) || namesLower.contains(where: { $0.hasPrefix(trimmed) }) { score = 75 }
            else if tokenLower.contains(trimmed) || namesLower.contains(where: { $0.contains(trimmed) }) || appLower.contains(where: { $0.contains(trimmed) }) { score = 55 }
            else if descLower.contains(trimmed) { score = 25 }

            if score > 0 {
                if !entry.isVariantToken { score += 5 }
                scored.append((score, entry))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.token < rhs.entry.token
        }
        return Array(scored.prefix(limit).map(\.entry))
    }

    private func pickBest(
        _ candidates: [BrewCaskCatalogEntry],
        appName: String,
        bundleFilename: String,
        wantsVariant: Bool
    ) -> BrewCaskCatalogEntry? {
        guard !candidates.isEmpty else { return nil }
        let appNorm = Self.normalizeIdentifier(appName)
        let stemNorm = Self.normalizeIdentifier((bundleFilename as NSString).deletingPathExtension)
        return candidates.max { lhs, rhs in
            score(lhs, appNorm: appNorm, stemNorm: stemNorm, bundleFilename: bundleFilename, wantsVariant: wantsVariant)
                < score(rhs, appNorm: appNorm, stemNorm: stemNorm, bundleFilename: bundleFilename, wantsVariant: wantsVariant)
        }
    }

    private func score(
        _ entry: BrewCaskCatalogEntry,
        appNorm: String,
        stemNorm: String,
        bundleFilename: String,
        wantsVariant: Bool
    ) -> Int {
        var s = 0
        if entry.isVariantToken == wantsVariant { s += 40 }
        if !entry.isVariantToken { s += 20 }
        if entry.tap == "homebrew/cask" { s += 10 }
        if entry.appBundleNames.contains(where: { $0.caseInsensitiveCompare(bundleFilename) == .orderedSame }) { s += 15 }
        let tokenNorm = Self.normalizeIdentifier(entry.token)
        if tokenNorm == stemNorm || tokenNorm == appNorm { s += 12 }
        if entry.names.contains(where: { Self.normalizeIdentifier($0) == appNorm || Self.normalizeIdentifier($0) == stemNorm }) { s += 10 }
        return s
    }

    static func appLooksLikeVariant(name: String, bundleFilename: String, bundleID: String) -> Bool {
        let combined = "\(name) \(bundleFilename) \(bundleID)".lowercased()
        let markers = ["beta", "nightly", "canary", "insiders", "dev", "preview", "alpha", "ea"]
        return markers.contains { marker in
            combined.range(of: "\\b\(marker)\\b", options: .regularExpression) != nil
        }
    }

    static func normalizeIdentifier(_ text: String) -> String {
        let scalars = text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }
}

/// Discovers locally installed apps and classifies them as Brew-managed, App Store,
/// convertible to Brew, or unmatched. Skips Purge itself and Apple system bundles.
nonisolated enum LocalAppDiscovery {
    static func discover(
        installedBrewCasks: [BrewInstalledPackage],
        catalogIndex: BrewCaskIndex,
        manualOverrides: [String: String] = [:],
        appDirectories: [URL]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) async -> [DiscoveredLocalApp] {
        await Task.detached(priority: .userInitiated) {
            let dirs = appDirectories ?? [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                homeDirectory.appendingPathComponent("Applications", isDirectory: true)
            ]
            let fm = FileManager.default

            var brewByAppPath: [String: BrewInstalledPackage] = [:]
            var brewByBundleFilename: [String: BrewInstalledPackage] = [:]
            var brewByBundleID: [String: BrewInstalledPackage] = [:]
            for pkg in installedBrewCasks where pkg.kind == .cask {
                for path in pkg.appPaths {
                    brewByAppPath[URL(fileURLWithPath: path).standardizedFileURL.path.lowercased()] = pkg
                }
                for name in pkg.appBundleNames {
                    brewByBundleFilename[name.lowercased()] = pkg
                }
                for bid in pkg.uninstallBundleIDs {
                    brewByBundleID[bid.lowercased()] = pkg
                }
            }

            var raw: [DiscoveredLocalApp] = []
            var seen: Set<String> = []

            for dir in dirs {
                guard let contents = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for url in contents where url.pathExtension.lowercased() == "app" {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
                    let stdPath = url.standardizedFileURL.path
                    guard seen.insert(stdPath).inserted else { continue }

                    let stem = url.deletingPathExtension().lastPathComponent
                    var displayName = stem
                    var bundleID = "unknown"
                    var shortVersion = ""
                    var buildVersion = ""

                    let infoURL = url.appendingPathComponent("Contents/Info.plist", isDirectory: false)
                    if let data = try? Data(contentsOf: infoURL),
                       let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                        if let id = plist["CFBundleIdentifier"] as? String, !id.isEmpty { bundleID = id }
                        if let d = plist["CFBundleDisplayName"] as? String, !d.isEmpty { displayName = d }
                        else if let n = plist["CFBundleName"] as? String, !n.isEmpty { displayName = n }
                        if let v = plist["CFBundleShortVersionString"] as? String { shortVersion = v }
                        if let b = plist["CFBundleVersion"] as? String { buildVersion = b }
                    }

                    let lowerBundle = bundleID.lowercased()
                    if lowerBundle.hasPrefix("com.apple.") { continue }
                    if let ownBundleID, lowerBundle == ownBundleID.lowercased() { continue }

                    let hasMASReceipt = fm.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
                    let resolvedSymlink = url.resolvingSymlinksInPath().path
                    let isCaskroomSymlink = resolvedSymlink.contains("/Caskroom/")

                    let origin: AppInstallOrigin
                    if let pkg = brewByAppPath[stdPath.lowercased()]
                        ?? brewByBundleFilename[url.lastPathComponent.lowercased()]
                        ?? (bundleID != "unknown" ? brewByBundleID[lowerBundle] : nil) {
                        origin = .brewCask(token: pkg.name, autoUpdates: pkg.autoUpdates, version: pkg.installedVersion)
                    } else if isCaskroomSymlink, let token = caskroomToken(from: resolvedSymlink) {
                        origin = .brewCask(token: token, autoUpdates: false, version: shortVersion)
                    } else if let overrideToken = manualOverrides[stdPath],
                              let entry = catalogIndex.entry(forToken: overrideToken) {
                        origin = .convertible(BrewCaskMatch(entry: entry, confidence: .manual))
                    } else if hasMASReceipt {
                        origin = .appStore
                    } else if let match = catalogIndex.match(
                        appName: displayName,
                        bundleFilename: url.lastPathComponent,
                        bundleID: bundleID
                    ) {
                        origin = .convertible(match)
                    } else {
                        origin = .unmatched
                    }

                    let bytes = FolderSizing.directoryByteSize(at: url)
                    raw.append(DiscoveredLocalApp(
                        id: stdPath,
                        name: displayName,
                        bundleFilename: url.lastPathComponent,
                        bundleID: bundleID,
                        version: shortVersion,
                        buildVersion: buildVersion,
                        path: stdPath,
                        sizeBytes: bytes,
                        hasMASReceipt: hasMASReceipt,
                        origin: origin
                    ))
                }
            }

            return raw.sorted { lhs, rhs in
                if lhs.origin.sortOrder != rhs.origin.sortOrder {
                    return lhs.origin.sortOrder < rhs.origin.sortOrder
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }.value
    }

    private static func caskroomToken(from path: String) -> String? {
        let components = path.split(separator: "/").map(String.init)
        guard let idx = components.firstIndex(of: "Caskroom"), idx + 1 < components.count else {
            return nil
        }
        return components[idx + 1]
    }
}
