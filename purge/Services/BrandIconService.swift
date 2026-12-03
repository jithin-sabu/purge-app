import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

/// A list row icon: a monochrome brand glyph, an installed app's icon drawn in
/// greyscale, or an SF Symbol.
enum BrandRowIcon: Equatable {
    /// A brand silhouette from the bundled Simple Icons set, drawn as a template
    /// so it takes the row's text colour in light and dark alike.
    case glyph(NSImage)
    /// The installed app's own icon, for a brand Simple Icons doesn't carry.
    case appIcon(NSImage)
    case symbol(String)

    static func == (lhs: BrandRowIcon, rhs: BrandRowIcon) -> Bool {
        switch (lhs, rhs) {
        case (.symbol(let a), .symbol(let b)):
            return a == b
        case (.glyph(let a), .glyph(let b)), (.appIcon(let a), .appIcon(let b)):
            return a === b
        case (.symbol, _), (.glyph, _), (.appIcon, _):
            return false
        }
    }
}

/// Resolves row icons for App Caches, Dev Tools and project groups. A known brand
/// gets its monochrome glyph. A definition with no glyph gets the icon of an app it
/// names, in greyscale, when that app is installed. Otherwise the definition's
/// `kind` picks an SF Symbol that says what the cache is. A cache with no
/// definition is often still named after its app, by bundle ID in
/// `~/Library/Caches` or by name in Application Support, and gets that app's icon.
/// Anything else gets `questionmark.folder`, so it looks different from known ones.
///
/// Main actor by name, not only by the project default: the caches below are
/// plain dictionaries, and a caller off the main actor could write them from
/// two threads at once. Swift 5 mode does not catch a synchronous caller that
/// does, so the annotation is the record of why (#236).
@MainActor
final class BrandIconService {
    static let shared = BrandIconService()

    static let unknownSymbolName = "questionmark.folder"
    static let projectFolderSymbolName = "folder.fill"

    private let imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    /// Fully-resolved row icons, keyed by the row's icon identity.
    ///
    /// `AdaptiveBrandIconImage` resolves inside `body`, and during a scan rows
    /// re-render on every flush, so a resolved icon is kept rather than looked up
    /// again (definition lookups, bundle reads) on the main thread.
    private var rowIconCache: [String: BrandRowIcon] = [:]

    /// Icons for installed `.app` bundles. A miss is kept too, so an app that isn't
    /// installed is not searched for again on every render.
    private var installedAppIconCache: [String: NSImage?] = [:]

    private init() {}

    // MARK: - Public API

    func rowIcon(forCacheItem item: CacheItem) -> BrandRowIcon {
        // Keyed on what resolution actually reads, not on the item: size and timestamps
        // churn constantly during a scan but never change which icon a row gets.
        let key = "c|\(item.definitionKey ?? "")|\(item.bundleID)|\(item.appName)"
        return cachedRowIcon(key: key) {
            let definitionKey = item.definitionKey
                ?? ExplanationDatabase.definitionKey(forFolderName: item.bundleID)
                ?? ExplanationDatabase.definitionKey(forFolderName: item.appName)
            if let definitionKey, let icon = icon(forDefinitionKey: definitionKey) {
                return icon
            }
            if let image = installedAppIcon(forFolderName: item.bundleID) {
                return .appIcon(image)
            }
            return .symbol(Self.unknownSymbolName)
        }
    }

    func rowIcon(forDevTool tool: DevTool) -> BrandRowIcon {
        cachedRowIcon(key: "t|\(tool.definitionKey)") {
            icon(forDefinitionKey: tool.definitionKey) ?? .symbol(Self.unknownSymbolName)
        }
    }

    func rowIcon(forProjectGroup group: ProjectGroup) -> BrandRowIcon {
        // The dominant artifact can change as sizes land mid-scan, so it belongs in the
        // key rather than being pinned to whatever was largest on first resolve.
        let dominantPath = group.artifacts.max(by: { $0.sizeBytes < $1.sizeBytes })?.path.path ?? ""
        let key = "g|\(dominantPath)|\(group.inferredTypes.map(String.init(describing:)).joined(separator: ","))"
        return cachedRowIcon(key: key) {
            uncachedRowIcon(forProjectGroup: group)
        }
    }

    // MARK: - Resolution

    private func uncachedRowIcon(forProjectGroup group: ProjectGroup) -> BrandRowIcon {
        if let dominant = group.artifacts.max(by: { $0.sizeBytes < $1.sizeBytes }) {
            if let slug = BrandIconMapping.slug(forArtifactKind: dominant.kind),
               let image = brandGlyph(slug: slug) {
                return .glyph(image)
            }
            if let pathSlug = BrandIconMapping.slug(forPathComponent: dominant.path.lastPathComponent),
               let image = brandGlyph(slug: pathSlug) {
                return .glyph(image)
            }
        }
        for type in group.inferredTypes {
            if let slug = BrandIconMapping.slug(forProjectType: type),
               let image = brandGlyph(slug: slug) {
                return .glyph(image)
            }
        }
        // A project really is a folder, so it keeps the folder rather than a kind.
        return .symbol(Self.projectFolderSymbolName)
    }

    /// Nil when the definition names no brand, no installed app and no kind.
    private func icon(forDefinitionKey key: String) -> BrandRowIcon? {
        if let slug = BrandIconMapping.slug(forDefinitionKey: key),
           let image = brandGlyph(slug: slug) {
            return .glyph(image)
        }
        if let image = installedDefinitionAppIcon(forDefinitionKey: key) {
            return .appIcon(image)
        }
        if let kind = ExplanationDatabase.kind(forKey: key) {
            return .symbol(kind.symbolName)
        }
        return nil
    }

    private func cachedRowIcon(key: String, resolve: () -> BrandRowIcon) -> BrandRowIcon {
        if let cached = rowIconCache[key] {
            return cached
        }
        let icon = resolve()
        rowIconCache[key] = icon
        return icon
    }

    /// The bundled white silhouette for a Simple Icons slug, marked as a template
    /// so SwiftUI tints it. Generated by `scripts/generate-brand-icons.mjs`.
    func brandGlyph(slug: String) -> NSImage? {
        let cacheKey = slug as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }
        guard let url = Bundle.main.url(forResource: slug, withExtension: "png", subdirectory: "BrandIcons")
            ?? Bundle.main.url(forResource: slug, withExtension: "png"),
              let image = NSImage(contentsOf: url)
        else { return nil }
        image.size = NSSize(width: AppStyle.Row.listIconFrameSize, height: AppStyle.Row.listIconFrameSize)
        image.isTemplate = true
        imageCache.setObject(image, forKey: cacheKey)
        return image
    }

    /// Cached icon for a known `.app` path. Prefer this over calling
    /// `NSWorkspace.shared.icon(forFile:)` in SwiftUI `body` — non-lazy uninstall
    /// rows re-evaluate often during size updates and sort.
    func installedAppIcon(at url: URL) -> NSImage {
        installedAppIcon(standardizedPath: url.standardizedFileURL.path)
    }

    /// The same, for a path that is already standardized, such as
    /// `InstalledApp.id`. Standardizing checks the disk, and the uninstaller
    /// draws hundreds of these (#457).
    func installedAppIcon(standardizedPath path: String) -> NSImage {
        let cacheKey = "p|\(path)"
        if let cached = installedAppIconCache[cacheKey], let image = cached {
            return image
        }
        let image = NSWorkspace.shared.icon(forFile: path)
        installedAppIconCache[cacheKey] = image
        return image
    }

    /// The icon, in greyscale, of an installed app the definition names: by its
    /// bundle IDs, the icon-only bundle IDs in `BrandIconMapping`, then by app name.
    /// Nil when it names none or none is installed.
    private func installedDefinitionAppIcon(forDefinitionKey key: String) -> NSImage? {
        let cacheKey = "g|\(key)"
        if let cached = installedAppIconCache[cacheKey] {
            return cached
        }
        let bundleIDs = ExplanationDatabase.allBundleIDs(forKey: key) + BrandIconMapping.iconBundleIDs(forDefinitionKey: key)
        let icon = bundleIDs.lazy.compactMap(installedAppIcon(bundleID:)).first
            ?? BrandIconMapping.applicationName(forDefinitionKey: key).flatMap(installedAppIcon(appName:))
        let image = icon.map(Self.greyscale)
        installedAppIconCache[cacheKey] = image
        return image
    }

    /// The icon, in greyscale, of the installed app a cache folder is named after:
    /// a bundle ID such as `com.anysphere.sand`, or an app name such as `Grok Bot`.
    private func installedAppIcon(forFolderName name: String) -> NSImage? {
        guard !name.isEmpty else { return nil }
        let cacheKey = "f|\(name)"
        if let cached = installedAppIconCache[cacheKey] {
            return cached
        }
        let icon = installedAppIcon(bundleID: name) ?? installedAppIcon(appName: name)
        let image = icon.map(Self.greyscale)
        installedAppIconCache[cacheKey] = image
        return image
    }

    /// For the year recap: the icon, in colour, of the app something Purge
    /// cleared belongs to. It follows the same trail the rows do, from the
    /// item's definition or a folder's name to an installed app. Nil when that
    /// trail ends anywhere but an installed app, and the recap then shows no
    /// icon at all. The rows' brand glyphs are too small to draw large.
    ///
    /// The app is usually named a folder or two above what was cleared, as in
    /// `Application Support/Claude/Cache`, so every folder of the path is
    /// tried, nearest first, and then the row's own name.
    func recapAppIcon(name: String, path: String?) -> NSImage? {
        let cacheKey = "r|\(name)|\(path ?? "")"
        if let cached = installedAppIconCache[cacheKey] {
            return cached
        }
        let folders = (path.map { ($0 as NSString).pathComponents } ?? [])
            .reversed()
            .filter { !Self.foldersNamingNoApp.contains($0) }
        // An app macOS knows of but cannot draw gets the system's blank
        // placeholder: one that was deleted and is still on the books, or a
        // helper with no icon of its own. A placeholder is worse than no icon,
        // so it counts as none and the search goes on. Arc's helper is listed
        // before Dia, and its placeholder used to end the search there.
        func own(_ image: NSImage?) -> NSImage? {
            image.flatMap { Self.isPlaceholder($0) ? nil : $0 }
        }
        var icon: NSImage?
        for candidate in folders + [name] where icon == nil {
            if let key = ExplanationDatabase.definitionKey(forFolderName: candidate) {
                let bundleIDs = ExplanationDatabase.allBundleIDs(forKey: key)
                    + BrandIconMapping.iconBundleIDs(forDefinitionKey: key)
                icon = bundleIDs.lazy.compactMap { own(self.installedAppIcon(bundleID: $0)) }.first
                    ?? own(BrandIconMapping.applicationName(forDefinitionKey: key).flatMap(installedAppIcon(appName:)))
            }
            // A group container is named after its app with the team's ID in
            // front, as in `6N38VWS5BX.ru.keepcoder.Telegram`.
            icon = icon ?? own(installedAppIcon(bundleID: candidate))
                ?? own(Self.withoutTeamID(candidate).flatMap(installedAppIcon(bundleID:)))
                ?? own(installedAppIcon(appName: candidate))
        }
        let flat = icon.map(Self.standardRange)
        installedAppIconCache[cacheKey] = flat
        return flat
    }

    /// The picture macOS shows for an app with no icon of its own, drawn small.
    private static let placeholderPixels: [UInt8]? = pixels(
        of: NSWorkspace.shared.icon(for: .applicationBundle), side: placeholderSide
    )
    private static let placeholderSide = 32

    /// Whether `icon` is the system's placeholder and not an app's own icon.
    /// The two are drawn small and compared. A little difference is allowed
    /// for, since the same picture can come back at another size.
    static func isPlaceholder(_ icon: NSImage) -> Bool {
        guard let generic = placeholderPixels, let own = pixels(of: icon, side: placeholderSide),
              generic.count == own.count else { return false }
        var difference = 0
        for index in generic.indices {
            difference += abs(Int(generic[index]) - Int(own[index]))
        }
        return Double(difference) / Double(generic.count) < 3
    }

    private static func pixels(of icon: NSImage, side: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        return bytes
    }

    /// The icon redrawn as a plain sRGB picture of a fixed size. An app's icon
    /// can carry wide-colour or extended-range artwork, and drawing one of
    /// those large makes SwiftUI treat the whole recap as extended-range
    /// content: rendered to a picture, the page around the icon came out grey.
    private static func standardRange(_ icon: NSImage) -> NSImage {
        let side = 256
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return icon }
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return icon }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let image = context.makeImage() else { return icon }
        return NSImage(cgImage: image, size: NSSize(width: side / 2, height: side / 2))
    }

    /// Folders on the way to a cache that say nothing about whose it is.
    nonisolated static let foldersNamingNoApp: Set<String> = [
        "/", "~", "Users", "Library", "Caches", "Cache", "Code Cache", "GPUCache", "Application Support",
        "Containers", "Group Containers", "Data", "Developer", "Logs", "tmp", "private", "var", "folders",
    ]

    /// `ru.keepcoder.Telegram` from `6N38VWS5BX.ru.keepcoder.Telegram`. Nil
    /// when the name does not start with a ten-character team ID.
    private static func withoutTeamID(_ name: String) -> String? {
        let parts = name.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 10,
              parts[0].allSatisfy({ $0.isUppercase || $0.isNumber }) else { return nil }
        return String(parts[1])
    }

    private static let greyscaleContext = CIContext()

    /// Desaturated once here rather than with a SwiftUI filter, which would run on
    /// every render of every row.
    private static func greyscale(_ icon: NSImage) -> NSImage {
        let side = AppStyle.Row.listIconFrameSize
        var rect = NSRect(x: 0, y: 0, width: side * 2, height: side * 2)
        guard let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return icon }
        let output = CIImage(cgImage: source).applyingFilter(
            "CIColorControls",
            parameters: [kCIInputSaturationKey: 0]
        )
        guard let image = greyscaleContext.createCGImage(output, from: output.extent) else { return icon }
        return NSImage(cgImage: image, size: NSSize(width: side, height: side))
    }

    private func installedAppIcon(bundleID: String) -> NSImage? {
        guard !bundleID.isEmpty else { return nil }
        let cacheKey = "b|\(bundleID)"
        if let cached = installedAppIconCache[cacheKey] {
            return cached
        }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        installedAppIconCache[cacheKey] = image
        return image
    }

    private func installedAppIcon(appName: String) -> NSImage? {
        let cacheKey = "n|\(appName)"
        if let cached = installedAppIconCache[cacheKey] {
            return cached
        }
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        let image = roots
            .map { ($0 as NSString).appendingPathComponent("\(appName).app") }
            .first { FileManager.default.fileExists(atPath: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0) }
        installedAppIconCache[cacheKey] = image
        return image
    }
}

/// A row icon: the monochrome brand glyph or the kind's SF Symbol, both in the
/// secondary text colour so light and dark look the same, or an app icon already
/// turned greyscale by the service.
struct AdaptiveBrandIconImage: View {
    enum Source: Equatable {
        case cacheItem(CacheItem)
        case devTool(DevTool)
        case projectGroup(ProjectGroup)
        /// A brand glyph by its Simple Icons slug, or the symbol if it isn't bundled.
        case glyph(slug: String, fallbackSymbol: String)
        case sfSymbol(String)
    }

    let source: Source
    /// When set, forces a square slot for alignment (e.g. project group headers).
    var squareSize: CGFloat?

    private var slotSize: CGFloat {
        squareSize ?? AppStyle.Row.listIconFrameSize
    }

    private var symbolPointSize: CGFloat {
        AppStyle.Row.sfSymbolPointSize * (slotSize / AppStyle.Row.listIconFrameSize)
    }

    var body: some View {
        switch resolved {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: symbolPointSize))
                .foregroundStyle(AppColors.textSecondary)
                .frame(width: slotSize, height: slotSize)
        case .glyph(let image):
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(AppColors.textSecondary)
                .frame(width: slotSize, height: slotSize)
        case .appIcon(let image):
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: slotSize, height: slotSize)
        }
    }

    private var resolved: BrandRowIcon {
        let service = BrandIconService.shared
        switch source {
        case .cacheItem(let item):
            return service.rowIcon(forCacheItem: item)
        case .devTool(let tool):
            return service.rowIcon(forDevTool: tool)
        case .projectGroup(let group):
            return service.rowIcon(forProjectGroup: group)
        case .glyph(let slug, let fallbackSymbol):
            return service.brandGlyph(slug: slug).map(BrandRowIcon.glyph) ?? .symbol(fallbackSymbol)
        case .sfSymbol(let name):
            return .symbol(name)
        }
    }
}
