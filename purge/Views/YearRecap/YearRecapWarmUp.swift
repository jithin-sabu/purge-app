import AppKit
import SwiftUI

/// Gets the recap ready before anyone opens it, so the opening animation has
/// the main thread to itself.
///
/// The recap's figures are worked out when Purge launches, so opening it reads
/// nothing from disk. What used to be left for the click is everything a first
/// drawing sets up: the pixel font is registered, text is measured and broken
/// into lines for the first time, the stamp and the app's icon are decoded,
/// and each named app's icon is found. All of that landed in the same moment
/// the cover began to move. Here it is done once, a little after launch.
enum YearRecapWarmUp {
    private static var warmedYear: Int?

    /// Warms the year's recap once a launch. A later call for the same year
    /// does nothing.
    static func run(_ recap: YearRecap, diskBytes: Int64) async {
        guard warmedYear != recap.year else { return }
        warmedYear = recap.year
        // Launch has its own work. This waits its turn.
        try? await Task.sleep(for: .seconds(AppStyle.Recap.warmUpDelay))

        AppFonts.registerPixel()
        let service = BrandIconService.shared
        for offender in [recap.freeloader, recap.situationship].compactMap({ $0 }) {
            _ = service.recapAppIcon(name: offender.name, path: offender.path)
            await Task.yield()
        }
        if let item = recap.biggestItem {
            _ = service.recapAppIcon(name: item.name, path: item.path)
        }
        for item in recap.topItems {
            _ = service.recapAppIcon(name: item.name, path: item.path)
            await Task.yield()
        }

        // Drawing the cover and the first screen once, to nowhere, is what
        // sets up the fonts, the line breaks and the pictures. One at a time,
        // with a breath between, so neither holds the main thread for long.
        for screen in [0, 1] {
            await Task.yield()
            let renderer = ImageRenderer(content: YearRecapView(recap: recap, diskBytes: diskBytes, startingAt: screen) {})
            renderer.scale = 1
            _ = renderer.cgImage
        }
    }
}
