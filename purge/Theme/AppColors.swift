import AppKit
import SwiftUI

/// Every colour in the app. The neutrals are a warm graphite: low-chroma greys
/// leaning slightly yellow, so light mode reads like paper rather than glare.
/// Tokens are named by job (text, surface, fill, border, action, status,
/// chart) so the name says where a colour belongs.
/// Views pick one of these instead of raw hex or SwiftUI's `.secondary` greys.
/// Plain white and black are only for shadows, masks, and glyphs on coloured
/// tiles. Values and contrast notes live in docs/design-system.md.
enum AppColors {
    // MARK: - Text

    /// Body text and titles. Warm graphite, not black: 13.8:1 on a light card.
    static let textPrimary = Color(light: 0x2E2D2B, dark: 0xECEAE6)
    /// Supporting text: metadata, captions, idle sidebar items. 6:1 or better.
    static let textSecondary = Color(light: 0x64625E, dark: 0xA6A39D)
    /// Icons, chevrons, placeholders and timestamps. Never a sentence someone
    /// has to read (3.8:1 light, 4.1:1 dark).
    static let textTertiary = Color(light: 0x85827C, dark: 0x807D78)

    // MARK: - Surfaces

    /// The window background.
    static let surfaceBase = Color(light: 0xF6F5F3, dark: 0x171615)
    /// Grouped content: cards, lists, sheets.
    static let surfaceCard = Color(light: 0xFFFFFF, dark: 0x1E1D1C)
    /// One step above whatever it sits on: menus, dropdowns, pickers, and the
    /// hover on the window background.
    static let surfaceRaised = Color(light: 0xFFFFFF, dark: 0x2B2A28)
    /// A hovered or selected row on a card. (Rows used `surfaceRaised` before,
    /// which is white on a white card in light mode, so hover never showed.)
    static let surfaceCardHover = Color(light: 0xF4F2EF, dark: 0x2A2927)

    // MARK: - Fills

    /// Secondary button fill, selected sidebar item, search fields, tracks.
    static let fillSecondary = Color(light: 0xEFEDEA, dark: 0x282725)
    static let fillSecondaryHover = Color(light: 0xE8E6E2, dark: 0x2F2E2C)
    static let fillSecondaryPressed = Color(light: 0xDFDCD8, dark: 0x373533)

    // MARK: - Borders

    static let borderSubtle = Color(light: 0xE6E3DF, dark: 0x302F2D)
    /// Borders that outline a control: secondary buttons, pickers, checkboxes.
    static let borderStrong = Color(light: 0xD5D2CD, dark: 0x3D3B38)

    // MARK: - Actions

    /// The one main action on a screen. Also the checkbox and focus accent.
    static let actionPrimary = Color(nsColor: actionPrimaryNSColor)
    static let actionPrimaryHover = Color(light: 0x42403D, dark: 0xF6F4F1)
    static let actionPrimaryPressed = Color(light: 0x2A2927, dark: 0xD8D5D0)
    /// Label colour on top of `actionPrimary`.
    static let onActionPrimary = Color(light: 0xFFFFFF, dark: 0x171615)
    /// Solid fill for confirming a move to Trash. White label on top.
    static let actionDestructive = Color(light: 0xD1312A, dark: 0xD9372D)
    static let actionDestructiveHover = Color(light: 0xBC2B25, dark: 0xE2453B)
    static let actionDestructivePressed = Color(light: 0xA92620, dark: 0xC4302A)

    // MARK: - Status

    static let statusSafeText = Color(light: 0x1F7A35, dark: 0x5FD36B)
    static let statusSafeFill = Color(light: 0xE6F4EA, dark: 0x1B2E22)
    static let statusCheckText = Color(light: 0x8A5300, dark: 0xF2B84B)
    static let statusCheckFill = Color(light: 0xFAEEDA, dark: 0x332910)
    static let statusDangerText = Color(light: 0xB4302A, dark: 0xF47468)
    static let statusDangerFill = Color(light: 0xFBE8E5, dark: 0x321B19)
    static let statusUnsureText = Color(light: 0x5A5853, dark: 0xA9A6A0)
    static let statusUnsureFill = Color(light: 0xEFEDEA, dark: 0x282725)

    // MARK: - Pull requests

    /// The Git Worktrees card's icons (#530), in the colours GitHub gives
    /// these states, so they read at a glance. Icons only, never text; each
    /// state has its own shape too, so colour is never the only difference.
    enum PullRequest {
        static let open = Color(light: 0x1A7F37, dark: 0x3FB950)
        static let merged = Color(light: 0x8250DF, dark: 0xA371F7)
        static let closed = Color(light: 0xCF222E, dark: 0xF85149)
    }

    // MARK: - Overlays

    /// The dimming layer behind the cleanup celebration while it fades in. The
    /// celebration follows the app's appearance and draws on `surfaceBase`, so
    /// its text and buttons use the ordinary tokens.
    static let scrim = Color.black.opacity(0.38)

    // MARK: - Accent

    /// The time highlight on the cleanup celebration. Light mode goes deeper so
    /// the bolt still reads on the pale background.
    static let accentCelebrate = Color(light: 0xD18F00, dark: 0xFFC70D)

    /// The user's macOS accent colour, only for copies of macOS's own controls,
    /// such as the switched-on switch in the System Settings guide (#450).
    static let systemControlAccent = Color(nsColor: .controlAccentColor)
    /// The knob on `systemControlAccent`, white as macOS draws it.
    static let systemControlKnob = Color.white

    // MARK: - Charts

    /// The Overview breakdown. The Okabe–Ito palette, made to stay distinct with
    /// any kind of color blindness: sky blue, blue, orange, vermillion, reddish
    /// purple. Light mode uses the published values; dark mode lifts each a
    /// little so it holds up on the dark card. Neighbours on the bar differ in
    /// lightness as well as hue.
    enum Chart {
        static let appCaches = Color(light: 0x56B4E9, dark: 0x6CC3F0)
        static let devTools = Color(light: 0x0072B2, dark: 0x3A94D0)
        static let largeFiles = Color(light: 0xE69F00, dark: 0xF0B020)
        static let apps = Color(light: 0xD55E00, dark: 0xE8772A)
        static let leftovers = Color(light: 0xCC79A7, dark: 0xDA93BA)
        /// Icon tiles carry a white glyph, which the pale sky blue and pink can't
        /// hold, so those two tiles use a deeper shade than their bar segment.
        /// Dev Tools goes deeper too in dark mode, so its tile stays apart from
        /// the App Caches one.
        static let appCachesTile = Color(light: 0x3399D3, dark: 0x3A9BD5)
        static let devToolsTile = Color(light: 0x0072B2, dark: 0x1E78BA)
        static let leftoversTile = Color(light: 0xB35A8D, dark: 0xBE6C9C)
        /// Close to the sidebar's "used" grey, and well apart from free space in
        /// both themes.
        static let everythingElse = Color(light: 0x8C8983, dark: 0xA8A49D)
        /// Free space on the storage bars.
        static let freeSpace = Color(light: 0xDAD7D2, dark: 0x4E4B47)
        /// The stripes across free space that mark purgeable space (#243). Between
        /// free space and "everything else" in lightness, so it reads as neither.
        static let purgeableStripe = Color(light: 0xAEAAA4, dark: 0x7A7671)

        /// The Everything else page's four buckets (#159), the Signal palette:
        /// each colour says what to do. Blue opens an app, amber is yours to
        /// review, coral is what Purge leaves alone because it doesn't consider it safe to delete, and grey is what macOS
        /// manages. They differ in lightness as well as hue, so they stay apart
        /// without colour vision.
        static let managedInApps = Color(light: 0x3E8FD3, dark: 0x5AA9E6)
        static let yourFiles = Color(light: 0xD39B2F, dark: 0xE3B04B)
        static let leftAlone = Color(light: 0xCC6655, dark: 0xD9786A)
        static let managedByMacOS = Color(light: 0x8A8781, dark: 0x6E6B66)
        /// Text on the first three bucket tiles, in both modes.
        static let bucketLabel = Color(light: 0x171615, dark: 0x171615)
        /// Text on the grey tile, which is dark in dark mode.
        static let managedByMacOSLabel = Color(light: 0x171615, dark: 0xF4F2EE)
    }

    // MARK: - Year recap

    /// The year recap (`2026.zip`). It has one look in both appearances, so a
    /// shared card is the same picture from every Mac, and each value is given
    /// twice. The bands start from the Overview chart colours and add tints of
    /// them, so twelve bands stay apart.
    enum Recap {
        static let paper = fixed(0xF6F5F3)
        static let ink = fixed(0x2E2D2B)
        static let secondary = fixed(0x64625E)
        /// Struck-out names, which sit below the headline.
        static let faded = fixed(0x9F9D99)
        /// Quiet squares on the day graph.
        static let quietMark = fixed(0xB4B1AC)
        /// The panel behind the day graph, and the idle part of the progress bar.
        static let panel = fixed(0xEBE9E5)
        static let hairline = fixed(0xDCDAD6)
        /// The stamp's disc. The lettering is part of the artwork.
        static let stampDisc = fixed(0xFFFFFF)
        /// The underside of the stamp, where its edge peels up: off-white,
        /// darker along the fold, with a faint edge.
        static let stampBack = fixed(0xD4D4D8)
        /// Along the curl: dark where it leaves the surface, bright on its
        /// crest, and deeper again toward the lifted tip.
        static let stampBackShade = fixed(0x8E8E96)
        static let stampBackLight = fixed(0xF4F4F6)
        static let stampBackDeep = fixed(0xBDBDC4)
        /// Light on the stamp's glossy face under the pointer.
        static let stampGlossLight = Color.white.opacity(0.5)
        static let stampGlossHot = Color.white.opacity(0.22)
        /// The shade the curl throws on the stamp beside the fold.
        static let stampCurlShade = Color.black.opacity(0.28)

        struct BandColor {
            let fill: Color
            /// Pale fills carry a dark label, the rest a white one.
            let usesDarkLabel: Bool
        }

        static let apps = BandColor(fill: fixed(0xD55E00), usesDarkLabel: false)
        static let largeFiles = BandColor(fill: fixed(0xE69F00), usesDarkLabel: true)
        static let leftovers = BandColor(fill: fixed(0xCC79A7), usesDarkLabel: true)
        static let otherCaches = BandColor(fill: fixed(0xBFE0F5), usesDarkLabel: true)
        /// Named caches and tools, by rank. As many as the recap ever names.
        /// The heart beside the signature on the thank-you.
        static let heart = fixed(0xD02B25)
        /// The light that runs along the busiest day's row: a pale orange.
        static let shine = fixed(0xFFBE78)
        /// A block's place in the mosaic before it has filled.
        static let emptyBlock = fixed(0xDDDAD4).opacity(0.55)
        /// One name marked out inside "Other caches", on the screen about it.
        static let carved = BandColor(fill: fixed(0x3F8FC9), usesDarkLabel: false)
        static let named: [BandColor] = [
            BandColor(fill: fixed(0x0072B2), usesDarkLabel: false),
            BandColor(fill: fixed(0x56B4E9), usesDarkLabel: true),
            BandColor(fill: fixed(0x009E73), usesDarkLabel: false),
            BandColor(fill: fixed(0x7CCBB2), usesDarkLabel: true),
            BandColor(fill: fixed(0x004B76), usesDarkLabel: false),
            BandColor(fill: fixed(0xF2C866), usesDarkLabel: true),
            BandColor(fill: fixed(0x5AA7D6), usesDarkLabel: true),
            BandColor(fill: fixed(0xF0E442), usesDarkLabel: true),
        ]
        /// The busiest day's row, and the label over a dark band.
        static let highlight = apps.fill
        static let labelOnDarkBand = Color.white
        static let labelOnPaleBand = fixed(0x2E2D2B).opacity(0.8)
        /// The fold across each band: lighter at the top, darker at the bottom,
        /// so rows of the same colour stay apart.
        static let foldLight = Color.white.opacity(0.13)
        static let foldDark = Color.black.opacity(0.07)
        static let cardShadow = Color.black.opacity(0.13)
        /// Under the recap where it lies over the app's window.
        static let overlayShadow = Color.black.opacity(0.32)
        static let stampShadow = Color.black.opacity(0.25)

        private static func fixed(_ value: UInt32) -> Color {
            Color(light: value, dark: value)
        }
    }

    // MARK: - AppKit

    /// AppKit checkbox / control accent, the same colour as `actionPrimary`.
    static var controlAccentNSColor: NSColor { actionPrimaryNSColor }

    private static let actionPrimaryNSColor = NSColor(light: 0x353431, dark: 0xECEAE6)
}

private extension NSColor {
    static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        let red = CGFloat((value >> 16) & 0xFF) / 255
        let green = CGFloat((value >> 8) & 0xFF) / 255
        let blue = CGFloat(value & 0xFF) / 255
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    convenience init(light: UInt32, dark: UInt32) {
        let light = NSColor.hex(light)
        let dark = NSColor.hex(dark)
        self.init(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(light: light, dark: dark))
    }
}
