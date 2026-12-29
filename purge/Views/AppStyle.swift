import AppKit
import CoreText
import SwiftUI

enum AppStyle {
    /// Corner radii. Action buttons and chips are capsules, so they take no
    /// radius token.
    enum Radius {
        /// Badges, progress bars, skeleton bars, small icon tiles.
        static let xs: CGFloat = 4
        /// Chips inside a field, dropdown rows, thumbnails.
        static let sm: CGFloat = 6
        /// Controls that hold a value: pickers, fields, segmented controls.
        static let md: CGFloat = 8
        /// Cards, list rows, sheets, notices.
        static let lg: CGFloat = 14
        /// Panels floating on the cleanup celebration.
        static let xl: CGFloat = 18
    }

    enum IconTile {
        static let size: CGFloat = 28
        /// Matches the outline of the bundled Apple Intelligence mark. Keep the
        /// radius proportional so the continuous curve scales with the tile.
        static let cornerRadiusRatio: CGFloat = 0.26

        static func shape(size: CGFloat = size) -> RoundedRectangle {
            RoundedRectangle(cornerRadius: size * cornerRadiusRatio, style: .continuous)
        }
    }

    enum Control {
        /// Shared height for inline pill controls (menu pickers, small text
        /// fields) so they line up when placed side by side.
        static let height: CGFloat = 28
    }

    enum Spacing {
        /// A title over its subtitle, badge padding.
        static let xxxSmall: CGFloat = 2
        static let xxSmall: CGFloat = 4
        /// An icon beside its label, rows in a tight list.
        static let xxSmallPlus: CGFloat = 6
        static let xSmall: CGFloat = 8
        static let small: CGFloat = 12
        static let medium: CGFloat = 16
        static let large: CGFloat = 24
        static let xLarge: CGFloat = 32
    }

    enum Row {
        static let compactHeight: CGFloat = 36
        static let parentHeight: CGFloat = 44
        static let listRowMinHeight: CGFloat = 52
        /// Scan row leading icon frame (brand PNGs and SF Symbol fallbacks).
        static let listIconFrameSize: CGFloat = 28
        /// Point size for SF Symbol row icons (e.g. simulator host, folder fallback).
        static let sfSymbolPointSize: CGFloat = 18
        /// Project group headers (node_modules, Flutter, etc.) — slightly smaller than scan rows (28pt).
        static let projectGroupIconSize: CGFloat = 16
        /// Aligns expanded artifact text with the project title (parent checkbox + spacing).
        static let projectArtifactLeadingInset: CGFloat = 24 + Spacing.small
        /// Inner horizontal padding for scan result cards (matches `ScanResultRow` chrome).
        static let scanCardHorizontalPadding: CGFloat = 14
    }

    /// One step of the type scale: family, size, weight, and the tracking
    /// (letter spacing, in points) that goes with the size. Onest has no
    /// optical sizes, so small text gets a little air and large text none.
    /// SF Rounded spaces itself at every size, so it takes no tracking (#263).
    struct TextStyle: Hashable {
        enum Family: Hashable {
            case onest
            case rounded
            case monospaced
            /// Geist Pixel, for the year recap's title, figures and headlines.
            case pixel
            /// Geist Pixel in every language, for the "2026.zip" wordmark. It is
            /// a name set in Latin letters and digits, which the face always has.
            case wordmark
            /// A handwriting face, for the name signed under the year recap's
            /// thank-you until a drawn signature replaces it.
            case signature
        }

        let family: Family
        let size: CGFloat
        let weight: Font.Weight
        let tracking: CGFloat

        var font: Font {
            font(for: Bundle.main.preferredLocalizations.first)
        }

        /// The font this style sets in an interface shown in `localization`.
        func font(for localization: String?) -> Font {
            switch family {
            case .onest: AppFonts.onest(size: size, weight: weight, localization: localization)
            case .rounded: .system(size: size, weight: weight, design: .rounded)
            case .monospaced: .system(size: size, weight: weight, design: .monospaced)
            case .pixel: AppFonts.pixel(size: size, localization: localization)
            case .wordmark: AppFonts.pixel(size: size, localization: nil)
            case .signature: .custom("SnellRoundhand-Bold", size: size)
            }
        }

        /// The same style at another weight, for emphasis.
        func weight(_ weight: Font.Weight) -> TextStyle {
            TextStyle(family: family, size: size, weight: weight, tracking: tracking)
        }

        /// SF Rounded at this style's size and weight, for sizes, units and
        /// percentages. System styles, such as `display`, come back unchanged.
        var numbers: TextStyle {
            // A pixel style stands in as semibold where the pixel face can't
            // set the language, and its figures match that weight.
            TextStyle(family: .rounded, size: size, weight: family == .pixel ? .semibold : weight, tracking: 0)
        }

        /// The system monospaced font at this style's size and weight, for
        /// paths and commands. Fixed-width glyphs carry their own space.
        func monospaced() -> TextStyle {
            TextStyle(family: .monospaced, size: size, weight: weight, tracking: 0)
        }
    }

    /// The type scale. Every `.font(...)` on text picks one of these, adding
    /// `.weight(...)` when it needs emphasis; no view sets a point size or
    /// tracking of its own. SF Rounded is kept for result numbers.
    enum Typography {
        /// Freed bytes on the cleanup celebration.
        static let display = TextStyle(family: .rounded, size: 56, weight: .bold, tracking: 0)
        /// Large totals: Overview, onboarding results.
        static let displaySmall = TextStyle(family: .rounded, size: 36, weight: .bold, tracking: 0)
        /// Onboarding and empty-state headings.
        static let title = onest(26, .semibold, tracking: 0)
        static let pageTitle = onest(20, .semibold, tracking: 0)
        /// Sheet titles, card headers, large buttons.
        static let sectionTitle = onest(15, .semibold, tracking: 0.1)
        /// Group headers, emphasis, regular buttons.
        static let headline = onest(13, .semibold, tracking: 0.15)
        static let body = onest(13, tracking: 0.15)
        /// List row titles, menu rows.
        static let rowTitle = onest(13, .medium, tracking: 0.15)
        /// Helper text under controls, small buttons.
        static let callout = onest(12, tracking: 0.25)
        /// Sizes, dates, paths.
        static let metadata = onest(11, tracking: 0.3)
        static let metadataEmphasis = onest(11, .medium, tracking: 0.3)
        /// Badges and count pills.
        static let micro = onest(10, .semibold, tracking: 0.4)
        /// File-type labels laid over a 28pt icon, where `micro` is too wide.
        static let iconLabel = onest(8, .semibold, tracking: 0.45)

        private static func onest(_ size: CGFloat, _ weight: Font.Weight = .regular, tracking: CGFloat) -> TextStyle {
            TextStyle(family: .onest, size: size, weight: weight, tracking: tracking)
        }
    }
}

extension View {
    /// Sets a type-scale style: its font and its tracking.
    func font(_ style: AppStyle.TextStyle) -> some View {
        self.font(style.font).tracking(style.tracking)
    }
}

extension Text {
    /// Sets a type-scale style: its font and its tracking.
    func font(_ style: AppStyle.TextStyle) -> Text {
        self.font(style.font).tracking(style.tracking)
    }

    /// `string` in `style`, with each figure and its unit, such as "4.71 GB",
    /// "110" or "5 MB", in SF Rounded, so a sentence built around a number
    /// shows it like the figures elsewhere on the page.
    init(figures string: String, style: AppStyle.TextStyle) {
        // A separator counts only between digits, so "Removed 3, but" keeps its comma in Onest.
        let figure = #/[0-9](?:[.,]?[0-9])*(?:\s?(?:[KMGT]?B|%))?/#
        var text = Text(verbatim: "")
        var index = string.startIndex
        for match in string.matches(of: figure) {
            text = text + Text(verbatim: String(string[index..<match.range.lowerBound])).font(style)
            text = text + Text(verbatim: String(match.output)).font(style.numbers)
            index = match.range.upperBound
        }
        self = text + Text(verbatim: String(string[index...])).font(style)
    }
}

extension View {
    /// Shared style for explanatory helper text in Settings, so caption styling
    /// can never drift between sections.
    func settingsCaption() -> some View {
        self.font(AppStyle.Typography.callout)
            .foregroundStyle(AppColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The grouped card Settings, About and a History entry draw their rows on: a
/// filled, outlined rounded rectangle, rows stacked edge to edge (#185).
struct InsetCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                AppColors.fillSecondary,
                in: RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                    .strokeBorder(AppColors.borderSubtle, lineWidth: 0.5)
            }
    }
}

// MARK: - Year recap

extension AppStyle {
    /// The year recap (`2026.zip`) is one fixed picture that scales with its
    /// width, like a slide. Every size on it is a share of that width, so the
    /// figures live here as tokens and the views hold no numbers.
    enum Recap {
        /// Width over height of a recap screen.
        static let aspectRatio: CGFloat = 16 / 10.4
        /// The recap's size in the app.
        static let sheetWidth: CGFloat = 900
        /// The shared image: 4:5 portrait.
        static let cardAspectRatio: CGFloat = 4 / 5
        static let exportSize = CGSize(width: 1080, height: 1350)
        /// The card is drawn at half its pixel size and twice the scale, the way
        /// a Retina screen draws it. Drawn at 1x, macOS thickens every glyph, and
        /// the pixel figures come out heavier than the ones on screen.
        static let exportScale: CGFloat = 2
        /// A headline longer than this many lines drops to the smaller size.
        static let headlineMaxLines = 4
        /// The cover's label, moving from one band to another: the name being
        /// retyped, the size counting, the chip's colour blending, and the
        /// label catching up with the pointer.
        static let tipRetypeDuration: Double = 0.42
        static let tipCountDuration: Double = 0.3
        static let tipColorBlends: Double = 0.22
        static let tipGlide: Double = 0.12
        /// The label swinging to the other side of the pointer near an edge.
        static let tipSwing: Double = 0.55
        /// How far a resting pointer has to move, in points, before the cover
        /// starts naming what is under it.
        static let tipWakesAfter: CGFloat = 3
        /// Past this share of the page, across or down, the cover's label sits
        /// on the near side of the pointer.
        static let tipFlipShare: CGFloat = 0.72
        /// A click in this share of the width, from the leading edge, goes back.
        static let backZone: CGFloat = 0.12
        /// How far down the sidebar the recap's pattern runs before it has faded out.
        static let sidebarWashHeight: CGFloat = 150
        /// The pattern is faint there, so it colours the sidebar without competing
        /// with it. A dark sidebar swallows more of it, so it gets more to start with.
        static func sidebarWashOpacity(dark: Bool) -> Double { dark ? 0.62 : 0.4 }
        /// A slight blur takes the hard edges off the blocks, so the wash reads as
        /// colour and not as a second layout behind the sidebar's own.
        static let sidebarWashBlur: CGFloat = 7
        /// The wash is sharp at the top and blurs as it goes down. Up to the
        /// first share of its height it is untouched, and from the second it is
        /// fully blurred.
        static let sidebarWashSharpUntil: CGFloat = 0.22
        static let sidebarWashBlurredFrom: CGFloat = 0.62
        /// The top row of the sidebar's pattern, on the lower rows' scale of 5 to
        /// 12. Short, so the rows that slide start near the top, where the wash
        /// is strongest. A tall first row there reads as plain straight bands.
        static let sidebarFirstRow: Double = 9
        /// The sidebar is narrow, so its rows slide further to show the breaks.
        static let sidebarShiftScale: Double = 2.2
        /// How much of the sidebar's own colour lies over the pattern, at the top
        /// and where the card begins. It is solid by the bottom.
        static func sidebarWashVeil(dark: Bool) -> (top: Double, middle: Double) {
            dark ? (0.42, 0.84) : (0.62, 0.92)
        }
        /// Between the navigation rows' radius and a card's.
        static let sidebarCardRadius: CGFloat = 10
        /// The card lets a little of the pattern through.
        static let sidebarCardOpacity: Double = 0.72
        /// The recap's name on its card in the sidebar.
        static let sidebarTitle = wordmark(18, tracking: 0.02)
        /// The stamp's artwork is drawn tilted by this much, so turning it back
        /// the same amount sets its lettering level.
        static let stampLevelAngle: Double = 15
        /// Pointing at the stamp peels one edge up: which edge, as an angle
        /// from the middle (0 is trailing, 90 is straight down), how far in
        /// the fold comes as a share of the radius, and the spring it lifts on.
        static let stampPeelAngle: Double = 38
        /// The deepest peel is the one that keeps the corner's tip under the
        /// pointer at the point where it stops following.
        static var stampPeelDepth: Double { stampPeelFollowUntil / (1 + stampFlapShare) }
        /// The flap is this share as deep as what was lifted. The curl takes the rest.
        static let stampFlapShare: Double = 0.82
        static let stampPeelSpring: Double = 0.38
        /// The edge that lifts follows the pointer, a little behind it. A
        /// pointer this near the middle, as a share of the radius, picks no edge.
        static let stampPeelFollow: Double = 0.05
        static let stampPeelDeadZone: Double = 0.2
        /// The lifted corner follows the pointer in from the rim until the
        /// pointer is this far in, as a share of the radius, and has lain
        /// back down flat by the second.
        static let stampPeelFollowUntil: Double = 0.74
        static let stampPeelFlatBy: Double = 0.93
        /// How much longer the peel takes to travel half-way round the rim.
        static let stampPeelSwing: Double = 0.5
        /// Specks in the grain of the stamp's coat.
        static let stampGrainSpecks = 2600
        /// The light on the stamp coming up and going as the pointer arrives and leaves.
        static let stampGlossFades: Double = 0.2
        /// How long the stamp takes to glide forward or back.
        static let stampGlideDuration: Double = 0.4
        // Moving between screens. Leaving the cover, its rows slide apart, and
        // each fact counts its figure up and types its headline in.
        // Between hurried and slow: quick enough to feel responsive, with a
        // sharp finish, and slow enough that each move can be followed.
        static let unzipDuration: Double = 1.0
        /// The recap turns its own pages. A screen stays this long after its
        /// animation has finished, which is the time to read the line that
        /// arrives last. The cover waits for a click, and the share screen is the end.
        /// The wait is the time it takes to read the words that arrive last:
        /// a moment to find them, then so long a word, at an unhurried pace of
        /// about 170 words a minute. Never less than the shortest, so a
        /// one-line screen is not rushed, and never more than the longest.
        static let readingLeadIn: Double = 1.4
        static let readingPerWord: Double = 0.35
        static let readingShortest: Double = 3.5
        static let readingLongest: Double = 6.5
        /// How far two fingers travel sideways on the trackpad to turn a page, in points.
        static let swipeDistance: CGFloat = 60
        /// A press held this long pauses the page. A shorter one is a click.
        static let holdToPauseAfter: Double = 0.22
        /// The arrow on the cover's pill nudges forward this often: out for
        /// the first share of that time, back for the second, then at rest.
        static let nudgeEvery: Double = 1.6
        static let nudgeOutShare: Double = 0.28
        static let nudgeBackShare: Double = 0.27
        /// The cover's rows keep sliding sideways while it waits, very slowly,
        /// each at its own speed. Shares of the pattern's width a second: the
        /// top row's speed, and how much faster each row below it goes.
        static let coverDriftSpeed: Double = 0.0053
        static let coverDriftStep: Double = 0.0037
        /// Opening the recap, the cover zips itself shut. The plate follows the
        /// rows, and the stamp is pressed on last.
        /// How long after launch the recap is made ready, in seconds.
        static let warmUpDelay: Double = 2
        /// The recap fading in over the window, and out again. The cover
        /// waits for the fade before it starts.
        static let overlayFade: Double = 0.28
        static let overlayShadowRadius: CGFloat = 40
        static let overlayShadowOffset: CGFloat = 18
        static let coverPlateArrives: Double = 0.4
        static let coverStampArrives: Double = 0.32
        static let coverStampPressedFrom: CGFloat = 1.8
        /// How much later each row of the cover starts, as a share of the whole.
        static let unzipStagger: Double = 0.14
        /// The cover's plate goes while the rows are still parting.
        static let plateFadeDuration: Double = 0.36
        /// The lit block changing from one fact to the next.
        static let pageTurnDuration: Double = 0.48
        /// The last fact's words fading out before the next ones start.
        static let wordsLeaveDuration: Double = 0.45
        /// As a headline deletes itself, the lines around it are gone by this
        /// share of the way through.
        static let wordsLeaveFadeShare: Double = 0.4
        /// Leaving the cover, the first figure starts counting when the rows
        /// are this far through sliding apart, which is when its zero shows.
        static let coverCountStartShare: Double = 0.5
        /// A block of the mosaic filling from the bottom as the count reaches
        /// it. The curve is a cubic Bezier, tuned by eye in the prototype: a
        /// slow start, a quick middle and a soft landing.
        static let fillCurve: (x1: Double, y1: Double, x2: Double, y2: Double) = (0.73, 0, 0.25, 1)
        /// A block fills in this share of the time the count spends on it, and
        /// never in less than the shortest, so a small block's fill can be seen.
        static let fillShare: Double = 0.2
        static let fillShortest: Double = 0.6
        /// A block's label shows once it is this full.
        static let fillLabelFrom: Double = 0.5
        /// The share card rearranging itself between its two forms. The list
        /// starts arriving this far through, each line this much after the
        /// one above, each taking this share of the whole, and rising by this
        /// share of a line's height.
        static let morphDuration: Double = 0.62
        static let morphRowsFrom: Double = 0.22
        static let morphRowStagger: Double = 0.09
        static let morphRowArrives: Double = 0.4
        static let morphRowRise: CGFloat = 0.3
        /// The words the caption gains start fading in this far through, and
        /// take this share of the whole.
        static let morphWordsFrom: Double = 0.3
        static let morphWordsArrive: Double = 0.55
        /// The share card coming up into place.
        static let cardArrives: Double = 0.7
        /// The app's icon springing in over a headline.
        static let factIconSpring: Double = 0.5
        static let factIconBounce: Double = 0.62
        /// The unit fading in beside the total once the count has stopped.
        static let unitArrives: Double = 0.35
        /// The even stretch takes this long whatever the total.
        static let coverCountSteadyDuration: Double = 0.9
        /// The fewest numbers a second the even stretch may run at.
        static let coverCountSlowestPace: Double = 30
        /// The numbers before the last few that slow down.
        static let coverCountBraked = 360
        /// The last few numbers tick over one at a time. Each waits this long
        /// before the next, longer every time, and the total follows the last wait.
        static let coverCountBeats: [Double] = [0.1, 0.16, 0.26, 0.4, 0.6]
        /// Seconds per character of a headline, and the most a headline may take.
        static let typingPerCharacter: Double = 0.035
        static let typingLongest: Double = 1.7
        /// The line under the headline arrives when the typing is this far along.
        static let settleAfterTyping: Double = 0.75
        static let settleDuration: Double = 0.42
        /// On the apps screen, each name takes this long to arrive, and this long
        /// to be struck out, with a pause between the steps.
        static let nameArrives: Double = 0.22
        static let nameStruck: Double = 0.38
        static let stepPause: Double = 0.5
        /// Where the strike line crosses a name, as a share of its height from the top.
        static let strikeHeightShare: CGFloat = 0.56
        /// How wide the blend between a name's two colours is, as a share of the name.
        static let strikeFeather: Double = 0.45
        /// How long the soft leading end of the strike line is, as a share of the name.
        static let strikeTipFeather: Double = 0.22
        /// Each square of the tally, and the longest the whole tally may take.
        static let tallySquareArrives: Double = 0.08
        static let tallyLongest: Double = 2.0
        /// The day graph's rows filling in.
        static let dayGraphGrowDuration: Double = 1.6
        /// The thank-you arrives a line at a time, this far apart.
        static let thanksStepDelay: Double = 0.55
        static let thanksLineArrives: Double = 0.5
        /// Once the day graph is full, a light runs along the busiest day's
        /// row, one line of squares after another: the top line first, then
        /// each line below it well behind. Seconds per column and per line,
        /// how long one square stays lit, how pale it goes, and how much it swells.
        static let shineColumnDelay: Double = 0.035
        static let shineLineDelay: Double = 0.16
        static let shineLength: Double = 0.26
        static let shineStrength: Double = 0.75
        static let shineSwell: CGFloat = 0.18
        /// The pause between the rows filling and the light.
        static let shinePause: Double = 0.25
        /// Squares stacked in one day's row of the day graph.
        static let dayRowDepth = 3
        static let namesShown = 6

        /// Sizes for one recap screen `width` points wide.
        struct Metrics {
            /// One hundredth of the width.
            let unit: CGFloat

            init(width: CGFloat) { unit = width / 100 }

            var height: CGFloat { unit * 100 / Recap.aspectRatio }

            // Frame
            var outerInset: CGFloat { unit * 3 }
            /// Level with the middle of the close button.
            var progressTop: CGFloat { unit * 2.45 }
            var progressHeight: CGFloat { unit * 0.3 }
            var progressGap: CGFloat { unit * 0.4 }
            /// The close button sits at the trailing end of the progress bar,
            /// which stops short to leave it room.
            var closeSize: CGFloat { unit * 3 }
            /// The same distance from the top edge and the trailing edge.
            var closeTop: CGFloat { unit * 1.1 }
            var closeTrailing: CGFloat { unit * 1.1 }
            var progressTrailing: CGFloat { unit * 5 }
            var artworkTop: CGFloat { unit * 5 }
            var artworkWidth: CGFloat { unit * 42 }
            var textLeading: CGFloat { unit * 49 }
            var textTrailing: CGFloat { unit * 4 }
            var textWidth: CGFloat { unit * 47 }

            // Cover
            var platePaddingHorizontal: CGFloat { unit * 6 }
            var platePaddingTop: CGFloat { unit * 3.4 }
            var platePaddingBottom: CGFloat { unit * 3 }
            var plateBrandIcon: CGFloat { unit * 2.5 }
            var plateBrandGap: CGFloat { unit * 0.5 }
            var plateBrandBelow: CGFloat { unit * 1.5 }
            var plateTaglineBelow: CGFloat { unit * 1.2 }
            var plateHintAbove: CGFloat { unit * 1.8 }
            /// The "Unzip" pill on the cover.
            var pillHeight: CGFloat { unit * 3.6 }
            var pillPaddingHorizontal: CGFloat { unit * 2.2 }
            var pillGap: CGFloat { unit * 0.7 }
            var pillNudge: CGFloat { unit * 0.7 }
            var coverStampInset: CGFloat { unit * 3.6 }

            // Stamp
            /// The stamp, shown large when it is clicked, over a blurred page.
            var stampLargeSize: CGFloat { unit * 44 }
            var stampLargeShadowRadius: CGFloat { unit * 1.6 }
            var stampLargeShadowOffset: CGFloat { unit * 0.9 }
            var stampBackdropBlur: CGFloat { unit * 1.1 }
            static let stampBackdropVeil: Double = 0.45
            var stampSize: CGFloat { unit * 14 }
            var stampLeading: CGFloat { unit * 38 }
            var stampTop: CGFloat { unit * 2.2 }
            var stampShadowRadius: CGFloat { unit * 0.5 }
            var stampShadowOffset: CGFloat { unit * 0.3 }

            // Text column
            /// Geist Pixel's line box is far taller than its digits, so a line of
            /// figures gives the spare room back, top and bottom.
            var figureTrimTop: CGFloat { -(unit * 17 * Recap.pixelTrimTop) }
            var figureTrimBottom: CGFloat { -(unit * 17 * Recap.pixelTrimBottom) }
            var coverTitleTrimTop: CGFloat { -(unit * 12 * Recap.pixelTrimTop) }
            var coverTitleTrimBottom: CGFloat { -(unit * 12 * Recap.pixelTrimBottomWithDescender) }
            var figureUnitGap: CGFloat { unit * 1.4 }
            var headlineAfterFigureGap: CGFloat { unit * 1.6 }
            var subGap: CGFloat { unit * 1.6 }
            var subLineGap: CGFloat { unit * 0.2 }
            var subMaxWidth: CGFloat { unit * 36 }
            var extrasGap: CGFloat { unit * 1.5 }
            var footerGap: CGFloat { unit * 2.2 }
            var footerPadding: CGFloat { unit * 1.1 }
            var hairline: CGFloat { max(0.5, unit * 0.12) }
            var footerIcon: CGFloat { unit * 2.3 }
            var footerIconGap: CGFloat { unit * 0.45 }
            var footerByLeading: CGFloat { unit * 0.55 }
            var footerByTrailing: CGFloat { unit * 0.5 }
            /// Back, pause and forward at the end of the footer line.
            var controlGap: CGFloat { unit * 0.6 }
            /// The glyph on every round button, the close button included.
            var roundGlyph: CGFloat { unit * 1.15 }

            // The app's icon over a headline, a little tilted
            var factIcon: CGFloat { unit * 7.2 }
            var factIconBelow: CGFloat { unit * 1.8 }
            var factIconShadowRadius: CGFloat { unit * 0.9 }
            var factIconShadowOffset: CGFloat { unit * 0.5 }
            static let factIconAngle: Double = -7
            /// It arrives small and turned further over, and springs upright
            /// to its tilt. Leaving, it shrinks a little as it fades.
            static let factIconArrivesFrom: CGFloat = 0.4
            static let factIconArrivesAngle: Double = -32
            static let factIconLeavesTo: CGFloat = 0.82

            // Thank-you
            var thanksLineGap: CGFloat { unit * 2.8 }
            var thanksWordGap: CGFloat { unit * 3.4 }
            /// More room than a fact leaves over the footer, so the signature has air under it.
            var thanksFooterGap: CGFloat { unit * 1.6 }
            var thanksParagraphGap: CGFloat { unit * 1.9 }
            var thanksLineSpacing: CGFloat { unit * 0.4 }
            var thanksMaxWidth: CGFloat { unit * 42 }
            var signatureHeight: CGFloat { unit * 2.3 }
            var signatureInset: CGFloat { unit * 0.9 }
            var heartHeight: CGFloat { unit * 1.95 }
            var heartGap: CGFloat { unit * 0.6 }

            // Struck-out names and the tally
            var namesGap: CGFloat { unit * 1.2 }
            var namesLineGap: CGFloat { unit * 0.2 }
            var strikeWidth: CGFloat { max(1, unit * 0.2) }
            var tallySquare: CGFloat { unit * 1.7 }
            var tallyGap: CGFloat { unit * 0.5 }
            var tallyMaxWidth: CGFloat { unit * 34 }

            // Mosaic
            var mosaicSeam: CGFloat { max(0.5, unit * 0.12) }
            var mosaicLabelLeading: CGFloat { unit * 0.7 }
            var mosaicLabelTop: CGFloat { unit * 0.5 }
            static let mosaicDimOpacity: Double = 0.16
            /// A name marked out inside "Other caches" is drawn to its share of
            /// that block, and never smaller than its label needs.
            var carvedMinWidth: CGFloat { unit * 13 }
            var carvedMinHeight: CGFloat { unit * 7 }
            static let carvedLargestShare: CGFloat = 0.7

            // Day graph
            var dayPanelPaddingVertical: CGFloat { unit * 1.6 }
            var dayPanelPaddingHorizontal: CGFloat { unit * 1.5 }
            var dayLabelWidth: CGFloat { unit * 4.2 }
            var dayMarkGap: CGFloat { unit * 0.35 }
            /// The room the longest row's squares may take.
            var dayMarksWidth: CGFloat { unit * 34.6 }
            var dayRowHeight: CGFloat { unit * 6.2 }
            static let dayPanelOpacity: Double = 0.55

            // Hover label on the cover
            var tipPaddingVertical: CGFloat { unit * 0.7 }
            var tipPaddingHorizontal: CGFloat { unit * 1.1 }
            var tipSwatch: CGFloat { unit * 1.1 }
            var tipGap: CGFloat { unit * 0.7 }
            var tipOffsetX: CGFloat { unit * 1.4 }
            var tipOffsetY: CGFloat { unit * 1.6 }

            // Share screen
            var shareCardLeading: CGFloat { unit * 4 }
            var shareCardAreaWidth: CGFloat { unit * 44 }
            var shareCardWidth: CGFloat { unit * 42.6 }
            var sharePanelLeading: CGFloat { unit * 53 }
            var sharePanelTextGap: CGFloat { unit * 0.8 }
            var sharePanelTextWidth: CGFloat { unit * 36 }
            var shareActionsGap: CGFloat { unit * 2.6 }
            var shareButtonGap: CGFloat { unit * 0.8 }
            // Choosing between the two cards
            var thumbWidth: CGFloat { unit * 7.4 }
            var thumbGap: CGFloat { unit * 1.4 }
            var thumbLabelGap: CGFloat { unit * 0.8 }
            var thumbsAbove: CGFloat { unit * 2.2 }
            var thumbOutline: CGFloat { max(1.5, unit * 0.3) }
            var thumbOutlineGap: CGFloat { unit * 0.35 }
            var thumbEdge: CGFloat { max(0.5, unit * 0.12) }
            var thumbLabel: TextStyle { Recap.text(unit * 1.2, .medium) }
            var replayGap: CGFloat { unit * 1.5 }
            var replay: TextStyle { Recap.text(unit * 1.45, .medium) }
            var xLogo: CGFloat { unit * 1.45 }
            var xLogoGap: CGFloat { unit * 0.6 }
            var saveGlyph: CGFloat { unit * 1.2 }
            var shareNoteGap: CGFloat { unit * 1.4 }
            var shareNoteIconGap: CGFloat { unit * 0.7 }
            var shareNotePaddingVertical: CGFloat { unit * 0.8 }
            var shareNotePaddingHorizontal: CGFloat { unit * 1.2 }
            /// The card starts this far below its place, and a little small.
            var cardRise: CGFloat { unit * 5 }
            static let cardArrivesFrom: CGFloat = 0.94
            var cardShadowRadius: CGFloat { unit * 2.2 }
            var cardShadowOffset: CGFloat { unit * 1.6 }

            // Type
            var coverTitle: TextStyle { Recap.wordmark(unit * 12) }
            var coverBrand: TextStyle { Recap.text(unit * 1.75, .semibold) }
            var coverTagline: TextStyle { Recap.text(unit * 1.6, .medium) }
            var coverHint: TextStyle { Recap.text(unit * 1.5, .semibold) }
            var figure: TextStyle { Recap.pixelFigure(unit * 17, tracking: -0.045) }
            var figureUnit: TextStyle { Recap.pixelFigure(unit * 5.1, tracking: 0.03) }
            var headline: TextStyle { Recap.pixel(unit * 6.1) }
            var headlineSmall: TextStyle { Recap.pixel(unit * 5) }
            var headlineAfterFigure: TextStyle { Recap.pixel(unit * 4.4) }
            var headlineAfterFigureSmall: TextStyle { Recap.pixel(unit * 3.8) }
            var sub: TextStyle { Recap.text(unit * 1.75, .regular) }
            var names: TextStyle { Recap.text(unit * 2.5, .regular) }
            var namesMore: TextStyle { Recap.text(unit * 2.5, .semibold) }
            var thanksLine: TextStyle { Recap.text(unit * 1.85, .regular) }
            var signature: TextStyle { TextStyle(family: .signature, size: unit * 3.2, weight: .regular, tracking: 0) }
            var footerBrand: TextStyle { Recap.text(unit * 1.68, .semibold) }
            var footerBy: TextStyle { Recap.text(unit * 1.5, .regular) }
            /// Small pixel type needs air between its letters, where the headlines pull theirs in.
            var footerTitle: TextStyle { Recap.wordmark(unit * 1.65, tracking: 0.02) }
            var mosaicLabel: TextStyle { Recap.text(unit * 1.15, .semibold) }
            var dayLabel: TextStyle { Recap.text(unit * 1.3, .semibold) }
            var tip: TextStyle { Recap.text(unit * 1.35, .semibold) }
            var shareTitle: TextStyle { Recap.pixel(unit * 3.6) }
            var shareText: TextStyle { Recap.text(unit * 1.45, .regular) }
            var shareNote: TextStyle { Recap.text(unit * 1.3, .regular) }
        }

        /// Sizes for the shared card, `width` points wide. On screen it is a
        /// preview; exported it is 1080 points wide. Same picture both times.
        struct CardMetrics {
            let unit: CGFloat

            init(width: CGFloat) { unit = width / 100 }

            static let patternHeightShare: CGFloat = 0.45
            static let bodyTopShare: CGFloat = 0.56
            /// The top row of the card's pattern, on the lower rows' scale of 5 to 12.
            static let patternFirstRow: Double = 40
            /// The card is narrower than the cover, so its rows slide further.
            static let patternShiftScale: Double = 1.6

            var margin: CGFloat { unit * 7 }
            var labelPaddingHorizontal: CGFloat { unit * 3.4 }
            var labelPaddingTop: CGFloat { unit * 2 }
            var labelPaddingBottom: CGFloat { unit * 1.8 }
            var labelHeight: CGFloat { unit * 10.2 }
            var stampSize: CGFloat { unit * 27 }
            var stampTrailing: CGFloat { unit * 5 }
            var stampShadowRadius: CGFloat { unit * 0.9 }
            var stampShadowOffset: CGFloat { unit * 0.6 }
            var figureTrimTop: CGFloat { -(unit * 28 * Recap.pixelTrimTop) }
            var figureTrimBottom: CGFloat { -(unit * 28 * Recap.pixelTrimBottom) }
            var figureUnitGap: CGFloat { unit * 2.4 }
            var captionGap: CGFloat { unit * 3.4 }
            /// The band at the foot of the card: the mark with a little room
            /// above and below it, and no more.
            var bandPadding: CGFloat { unit * 2.6 }
            var bandHeight: CGFloat { brandIcon + bandPadding * 2 }
            var brandIcon: CGFloat { unit * 5.6 }
            var brandGap: CGFloat { unit * 0.9 }

            // The card that lists the biggest things. Its pattern is a strip,
            // which leaves room for the list.
            static let topPatternHeightShare: CGFloat = 0.26
            /// Set so the room between the pattern and the total is about the
            /// room between the last line of the list and the band at the foot.
            static let topBodyTopShare: CGFloat = 0.35
            var topStampSize: CGFloat { unit * 22 }
            var topFigureTrimTop: CGFloat { -(unit * 15 * Recap.pixelTrimTop) }
            var topFigureTrimBottom: CGFloat { -(unit * 15 * Recap.pixelTrimBottom) }
            var topCaptionGap: CGFloat { unit * 2.6 }
            var topRowsGap: CGFloat { unit * 2.6 }
            var topRowHeight: CGFloat { unit * 8.6 }
            var topRowGap: CGFloat { unit * 2.4 }
            var topChip: CGFloat { unit * 4.2 }
            var topIcon: CGFloat { unit * 6.4 }
            var topHairline: CGFloat { max(0.5, unit * 0.25) }
            var topFigure: TextStyle { Recap.pixelFigure(unit * 15, tracking: -0.045) }
            var topFigureUnit: TextStyle { Recap.pixelFigure(unit * 4.8, tracking: 0.03) }
            var topCaption: TextStyle { Recap.text(unit * 3.4, .regular) }
            var topRank: TextStyle { Recap.pixelFigure(unit * 4.6) }
            var topRankWidth: CGFloat { unit * 4.4 }
            var topName: TextStyle { Recap.text(unit * 4, .medium) }
            var topSize: TextStyle { Recap.text(unit * 4, .semibold) }

            var label: TextStyle { Recap.wordmark(unit * 5) }
            var figure: TextStyle { Recap.pixelFigure(unit * 28, tracking: -0.045) }
            var figureUnit: TextStyle { Recap.pixelFigure(unit * 8.4, tracking: 0.03) }
            var caption: TextStyle { Recap.text(unit * 4.3, .regular) }
            var brand: TextStyle { Recap.text(unit * 3.7, .semibold) }
            var address: TextStyle { Recap.text(unit * 3.2, .medium) }
        }

        /// Geist Pixel at `size`. `tracking` is a share of the size: the pixel
        /// face is wide, so headlines pull in a little and the big figures more.
        static func pixel(_ size: CGFloat, tracking: CGFloat = -0.03) -> TextStyle {
            TextStyle(family: .pixel, size: size, weight: .regular, tracking: size * tracking)
        }

        /// The "2026.zip" wordmark, in Geist Pixel whatever the language.
        static func wordmark(_ size: CGFloat, tracking: CGFloat = -0.03) -> TextStyle {
            TextStyle(family: .wordmark, size: size, weight: .regular, tracking: size * tracking)
        }

        /// A number in Geist Pixel. Where the pixel face cannot set the
        /// language (Chinese, Japanese, Russian, Arabic), numbers are SF Rounded as they
        /// are everywhere else in Purge, not the interface font.
        static func pixelFigure(_ size: CGFloat, tracking: CGFloat = -0.03) -> TextStyle {
            AppFonts.usesPixel(for: Bundle.main.preferredLocalizations.first)
                ? pixel(size, tracking: tracking)
                : TextStyle(family: .rounded, size: size, weight: .semibold, tracking: 0)
        }

        static func text(_ size: CGFloat, _ weight: Font.Weight) -> TextStyle {
            TextStyle(family: .onest, size: size, weight: weight, tracking: 0)
        }

        /// Line height of a pixel headline, as a multiple of its size.
        static let headlineLineHeight: CGFloat = 1.02
        /// The room above a pixel capital and below the baseline that a line of
        /// figures does not use, as shares of the size.
        static let pixelTrimTop: CGFloat = 0.25
        static let pixelTrimBottom: CGFloat = 0.26
        /// The same below a word with a descender, such as "zip".
        static let pixelTrimBottomWithDescender: CGFloat = 0.06
    }
}

/// Hairline separator inset from card edges (matches card content horizontal padding).
struct InsetCardDivider: View {
    var horizontalInset: CGFloat = AppStyle.Spacing.medium

    var body: some View {
        Rectangle()
            .fill(AppColors.borderSubtle)
            .frame(height: 0.5)
            .padding(.horizontal, horizontalInset)
    }
}

/// Onest for text, SF Rounded for figures.
///
/// `Resources/Fonts/OnestText.ttf` is Onest (SIL Open Font License, see
/// `Onest-OFL.txt`) with its ten digits removed, so a digit inside ordinary text
/// falls back to the system font. It is registered for this process, which lets
/// SwiftUI's own `.weight(_:)` drive the variable weight axis. Text that shows
/// sizes, units or percentages uses `TextStyle.numbers` instead.
///
/// CoreText reads a registered font from its path again while the app runs,
/// and the bundle's path can go away: Xcode cleans or replaces a debug build,
/// and a user drags Purge from Downloads to Applications. On 2026-10-24 a
/// running build lost its bundle and every label turned into the system font
/// until a rebuild put the file back. So `register()` copies the font into
/// Application Support, where nothing moves it, and registers the copy. It
/// runs from `applicationWillFinishLaunching`, before the first paint.
///
/// Onest has no Arabic letters, and CoreText fills them in from Geeza Pro,
/// which has only two weights and matches nothing else on the Mac. So an
/// Arabic interface uses the system font, whose Arabic is SF Arabic.
enum AppFonts {
    private static let resourceName = "OnestText"
    private static var registration: Bool?

    /// Registers Onest for this process once; later calls return the same answer.
    @discardableResult
    static func register() -> Bool {
        if let registration { return registration }
        let result = registerOnce()
        registration = result
        return result
    }

    private static func registerOnce() -> Bool {
        guard let bundled = Bundle.main.url(forResource: resourceName, withExtension: "ttf") else { return false }
        // The test host shares the user's Application Support folder, so it
        // registers the bundle's copy and writes nothing (#181).
        let url = TestHost.isActive() ? bundled : (stableCopy(of: bundled, in: stableFolder) ?? bundled)
        var error: Unmanaged<CFError>?
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
    }

    private static var stableFolder: URL {
        AppSupportFolder.url().appendingPathComponent("Fonts", isDirectory: true)
    }

    /// The font at `bundled`, copied into `folder` when the copy there is
    /// missing or differs. Returns nil when the copy cannot be made, and the
    /// caller registers the bundled file instead.
    static func stableCopy(of bundled: URL, in folder: URL) -> URL? {
        let copy = folder.appendingPathComponent(bundled.lastPathComponent)
        do {
            let data = try Data(contentsOf: bundled)
            if (try? Data(contentsOf: copy)) != data {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: copy, options: .atomic)
            }
            return copy
        } catch {
            return nil
        }
    }

    static func onest(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        onest(size: size, weight: weight, localization: Bundle.main.preferredLocalizations.first)
    }

    static func onest(size: CGFloat, weight: Font.Weight, localization: String?) -> Font {
        // Without the font file, fall back to the system font, not a missing face.
        usesOnest(for: localization) && register()
            ? Font.custom("Onest", size: size).weight(weight)
            : Font.system(size: size, weight: weight)
    }

    // MARK: Geist Pixel

    /// Geist Pixel Square (SIL Open Font License, see `GeistPixel-OFL.txt`), the
    /// display face of the year recap. Registered the first time the recap
    /// needs it, the same way as Onest and for the same reason.
    static let pixelFontName = "GeistPixel-Square"
    private static var pixelRegistration: Bool?

    @discardableResult
    static func registerPixel() -> Bool {
        if let pixelRegistration { return pixelRegistration }
        var result = false
        if let bundled = Bundle.main.url(forResource: pixelFontName, withExtension: "ttf") {
            let url = TestHost.isActive() ? bundled : (stableCopy(of: bundled, in: stableFolder) ?? bundled)
            var error: Unmanaged<CFError>?
            result = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        }
        pixelRegistration = result
        return result
    }

    /// Whether Geist Pixel can set a recap line in `localization`. It has only
    /// Latin letters, Turkish ones included. Russian, Arabic, Chinese and
    /// Japanese take the interface's own font, so a headline is not half pixels and half
    /// something else.
    static func usesPixel(for localization: String?) -> Bool {
        guard let localization else { return true }
        return !["ar", "ja", "ru", "zh"].contains { localization.hasPrefix($0) }
    }

    static func pixel(size: CGFloat, localization: String?) -> Font {
        usesPixel(for: localization) && registerPixel()
            ? Font.custom(pixelFontName, size: size)
            : onest(size: size, weight: .semibold, localization: localization)
    }

    /// The same choice as `pixel(size:localization:)`, as an `NSFont`, for
    /// measuring where a headline's lines break.
    static func pixelNSFont(size: CGFloat, localization: String?) -> NSFont {
        if usesPixel(for: localization), registerPixel(), let font = NSFont(name: pixelFontName, size: size) {
            return font
        }
        if usesOnest(for: localization), register(), let font = NSFont(name: "Onest", size: size) {
            return NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        }
        return .systemFont(ofSize: size, weight: .semibold)
    }

    /// Whether Onest can set the interface in `localization`.
    static func usesOnest(for localization: String?) -> Bool {
        localization != "ar"
    }
}
