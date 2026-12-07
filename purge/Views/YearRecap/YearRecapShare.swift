import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The image a user shares: the artwork, the recap's name, the year's total,
/// the stamp and the Purge mark. It names no app and no file, so it is safe to
/// post without a second look.
struct YearRecapShareCard: View {
    let recap: YearRecap
    let width: CGFloat

    private typealias Card = AppStyle.Recap.CardMetrics

    var body: some View {
        let metrics = Card(width: width)
        let height = width / AppStyle.Recap.cardAspectRatio
        let seam = height * Card.patternHeightShare
        let figure = YearRecapCopy.figure(recap.headlineBytes)
        ZStack(alignment: .topLeading) {
            AppColors.Recap.paper

            YearRecapPatternView(
                recap: recap,
                pattern: YearRecapPattern(
                    seed: recap.patternSeed,
                    firstRowHeight: Card.patternFirstRow,
                    shiftScale: Card.patternShiftScale
                )
            )
            .frame(width: width, height: seam)

            // The recap's name, as a label on the seam, with the stamp across from it.
            Text(verbatim: YearRecapCopy.title(year: recap.year))
                .font(metrics.label)
                .foregroundStyle(AppColors.Recap.paper)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, metrics.labelPaddingHorizontal)
                .padding(.top, metrics.labelPaddingTop)
                .padding(.bottom, metrics.labelPaddingBottom)
                .frame(height: metrics.labelHeight)
                .background(AppColors.Recap.ink)
                .offset(x: metrics.margin, y: seam - metrics.labelHeight / 2)

            YearRecapStamp(
                size: metrics.stampSize,
                shadowRadius: metrics.stampShadowRadius,
                shadowOffset: metrics.stampShadowOffset
            )
            .offset(x: width - metrics.stampTrailing - metrics.stampSize, y: seam - metrics.stampSize / 2)

            VStack(alignment: .leading, spacing: metrics.captionGap) {
                HStack(alignment: .lastTextBaseline, spacing: metrics.figureUnitGap) {
                    Text(verbatim: figure.value)
                        .font(metrics.figure)
                    Text(verbatim: figure.unit)
                        .font(metrics.figureUnit)
                }
                .foregroundStyle(AppColors.Recap.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, metrics.figureTrimTop)
                .padding(.bottom, metrics.figureTrimBottom)

                Text(figures: YearRecapCopy.shareCaption(year: recap.year), style: metrics.caption)
                    .foregroundStyle(AppColors.Recap.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: width - metrics.margin * 2, alignment: .leading)
            .offset(x: metrics.margin, y: height * Card.bodyTopShare)

            YearRecapCardFooter(metrics: metrics)
                .frame(width: width)
                .offset(y: height - metrics.bandHeight)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(YearRecapCopy.title(year: recap.year)). \(YearRecapCopy.size(recap.headlineBytes)) \(YearRecapCopy.shareCaption(year: recap.year))")
    }
}

/// The foot of both cards: Purge's mark and its website, on a band a shade
/// darker than the paper that runs the card's full width. The band sets the
/// mark apart from what is above it. On the card that lists apps, the mark
/// would otherwise read as one more row of the list.
struct YearRecapCardFooter: View {
    let metrics: AppStyle.Recap.CardMetrics

    var body: some View {
        HStack(alignment: .center, spacing: metrics.brandGap) {
            YearRecapAppIcon(size: metrics.brandIcon)
            Text(verbatim: YearRecapCopy.brand)
                .font(metrics.brand)
                .foregroundStyle(AppColors.Recap.ink)
            Spacer(minLength: 0)
            Text(verbatim: YearRecapCopy.address)
                .font(metrics.address)
                .foregroundStyle(AppColors.Recap.secondary)
        }
        .padding(.horizontal, metrics.margin)
        .frame(height: metrics.bandHeight)
        .background(AppColors.Recap.panel)
    }
}

/// Which picture is shared: the total alone, or the total with the biggest
/// things of the year listed under it.
enum YearRecapShareCardKind: Hashable {
    case total
    case top
}

/// The second card: the total, and under it the biggest named things of the
/// year with their sizes. Each has its app's icon where Purge can find that
/// app on this Mac, and a chip in its band's colour where it cannot.
///
/// Unlike the first card this one names what was cleared, so it is only ever
/// shared when the user picks it, with the picture in front of them.
struct YearRecapTopCard: View {
    let recap: YearRecap
    let width: CGFloat

    private typealias Card = AppStyle.Recap.CardMetrics

    var body: some View {
        let metrics = Card(width: width)
        let height = width / AppStyle.Recap.cardAspectRatio
        let seam = height * Card.topPatternHeightShare
        let figure = YearRecapCopy.figure(recap.headlineBytes)
        let items = recap.topItems
        ZStack(alignment: .topLeading) {
            AppColors.Recap.paper

            // The same artwork as the first card, at the same size, not
            // squeezed to fit. This card shows the lower part of it: the tall
            // top row runs off the top edge and the rows that slide stay whole.
            YearRecapPatternView(
                recap: recap,
                pattern: YearRecapPattern(
                    seed: recap.patternSeed,
                    firstRowHeight: Card.patternFirstRow,
                    shiftScale: Card.patternShiftScale
                )
            )
            .frame(width: width, height: height * Card.patternHeightShare)
            .frame(width: width, height: seam, alignment: .bottom)
            .clipped()

            Text(verbatim: YearRecapCopy.title(year: recap.year))
                .font(metrics.label)
                .foregroundStyle(AppColors.Recap.paper)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, metrics.labelPaddingHorizontal)
                .padding(.top, metrics.labelPaddingTop)
                .padding(.bottom, metrics.labelPaddingBottom)
                .frame(height: metrics.labelHeight)
                .background(AppColors.Recap.ink)
                .offset(x: metrics.margin, y: seam - metrics.labelHeight / 2)

            YearRecapStamp(
                size: metrics.topStampSize,
                shadowRadius: metrics.stampShadowRadius,
                shadowOffset: metrics.stampShadowOffset
            )
            .offset(x: width - metrics.stampTrailing - metrics.topStampSize, y: seam - metrics.topStampSize / 2)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline, spacing: metrics.figureUnitGap) {
                    Text(verbatim: figure.value)
                        .font(metrics.topFigure)
                    Text(verbatim: figure.unit)
                        .font(metrics.topFigureUnit)
                }
                .foregroundStyle(AppColors.Recap.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, metrics.topFigureTrimTop)
                .padding(.bottom, metrics.topFigureTrimBottom)

                Text(figures: YearRecapCopy.topCaption(year: recap.year), style: metrics.topCaption)
                    .foregroundStyle(AppColors.Recap.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, metrics.topCaptionGap)
                    .padding(.bottom, metrics.topRowsGap)

                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Rectangle()
                            .fill(AppColors.Recap.hairline)
                            .frame(height: metrics.topHairline)
                    }
                    YearRecapTopRow(recap: recap, item: item, metrics: metrics, rank: index + 1)
                }
            }
            .frame(width: width - metrics.margin * 2, alignment: .leading)
            .offset(x: metrics.margin, y: height * Card.topBodyTopShare)

            YearRecapCardFooter(metrics: metrics)
                .frame(width: width)
                .offset(y: height - metrics.bandHeight)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(items))
    }

    private func label(_ items: [YearRecap.Band]) -> String {
        let listed = items.map { "\($0.name) \(YearRecapCopy.size($0.bytes))" }
            .formatted(.list(type: .and))
        return "\(YearRecapCopy.title(year: recap.year)). \(YearRecapCopy.size(recap.headlineBytes)) \(YearRecapCopy.topCaption(year: recap.year)) \(listed)"
    }
}

/// One line of the list: the app's icon where Purge can find that app on this
/// Mac, or a chip in the band's colour where it cannot, then the name and size.
struct YearRecapTopRow: View {
    let recap: YearRecap
    let item: YearRecap.Band
    let metrics: AppStyle.Recap.CardMetrics

    /// Its place in the list, from 1.
    let rank: Int

    var body: some View {
        HStack(alignment: .center, spacing: metrics.topRowGap) {
            // Every row has its place in the list and no icon. Not everything
            // on the list is an app, and icons on some rows and not on others
            // looked like the others had failed to load.
            Text(verbatim: rank.formatted())
                .font(metrics.topRank)
                .foregroundStyle(AppColors.Recap.faded)
                .lineLimit(1)
                .fixedSize()
                .frame(width: metrics.topRankWidth, alignment: .leading)

            Text(verbatim: item.name)
                .font(metrics.topName)
                .foregroundStyle(AppColors.Recap.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(figures: YearRecapCopy.size(item.bytes), style: metrics.topSize)
                .foregroundStyle(AppColors.Recap.ink)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(height: metrics.topRowHeight)
    }
}

/// The card on the share screen, which is both cards at once.
///
/// The two cards share nearly everything, so changing from one to the other
/// is not a swap. It is one card rearranging itself: the pattern shortens,
/// the label and the stamp go up with its edge, the total shrinks and moves
/// up, and the list arrives a line at a time. `progress` is how far along
/// that is, 0 for the total alone and 1 for the list. At each end it is drawn
/// exactly as `YearRecapShareCard` and `YearRecapTopCard` are, which are the
/// pictures that get shared.
struct YearRecapMorphCard: View, Animatable {
    let recap: YearRecap
    let width: CGFloat
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private typealias Card = AppStyle.Recap.CardMetrics

    private func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat {
        from + (to - from) * CGFloat(progress)
    }

    /// How far in one line of the list is. Each starts a little after the one above.
    private func arrival(ofRow index: Int) -> Double {
        let start = AppStyle.Recap.morphRowsFrom + Double(index) * AppStyle.Recap.morphRowStagger
        return min(1, max(0, (progress - start) / AppStyle.Recap.morphRowArrives))
    }

    /// The line under the total, which gains a few words for the list.
    ///
    /// Each caption is set once, at its own card's size, and scaled to the
    /// size in between. Setting the type at every size along the way would
    /// re-break the line as it shrank, and the words would jump about.
    ///
    /// Where the longer caption is the shorter one with more on the end, the
    /// shared words are a single piece of text that never changes, and only
    /// the added words fade in after it. Where a language words the two
    /// differently, one caption fades into the other.
    private func caption(_ metrics: Card) -> some View {
        let unit = metrics.unit
        let short = YearRecapCopy.shareCaption(year: recap.year)
        let long = YearRecapCopy.topCaption(year: recap.year)
        let size = between(unit * 4.3, unit * 3.4)
        let added = min(1, max(0, (progress - AppStyle.Recap.morphWordsFrom) / AppStyle.Recap.morphWordsArrive))
        let eased = added * added * (3 - 2 * added)
        let color = AppColors.Recap.secondary
        return YearRecapCaptionBlend(progress: progress) {
            if long.hasPrefix(short) {
                // Only here to give the short caption's height.
                Text(figures: short, style: metrics.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                (Text(figures: short, style: metrics.topCaption).foregroundColor(color)
                    + Text(figures: String(long.dropFirst(short.count)), style: metrics.topCaption)
                    .foregroundColor(color.opacity(eased)))
                    .fixedSize(horizontal: false, vertical: true)
                    .scaleEffect(size / (unit * 3.4), anchor: .topLeading)
            } else {
                Text(figures: short, style: metrics.caption)
                    .foregroundColor(color)
                    .fixedSize(horizontal: false, vertical: true)
                    .scaleEffect(size / (unit * 4.3), anchor: .topLeading)
                    .opacity(1 - eased)
                Text(figures: long, style: metrics.topCaption)
                    .foregroundColor(color)
                    .fixedSize(horizontal: false, vertical: true)
                    .scaleEffect(size / (unit * 3.4), anchor: .topLeading)
                    .opacity(eased)
            }
        }
    }

    var body: some View {
        let metrics = Card(width: width)
        let unit: CGFloat = metrics.unit
        let height: CGFloat = width / AppStyle.Recap.cardAspectRatio
        let seam: CGFloat = height * between(Card.patternHeightShare, Card.topPatternHeightShare)
        let stampSize: CGFloat = between(metrics.stampSize, metrics.topStampSize)
        let figureSize: CGFloat = between(unit * 28, unit * 15)
        let unitSize: CGFloat = between(unit * 8.4, unit * 4.8)
        let figure = YearRecapCopy.figure(recap.headlineBytes)
        let labelY: CGFloat = seam - metrics.labelHeight / 2
        let stampX: CGFloat = width - metrics.stampTrailing - stampSize
        let stampY: CGFloat = seam - stampSize / 2
        let figureTrimTop: CGFloat = -(figureSize * AppStyle.Recap.pixelTrimTop)
        let figureTrimBottom: CGFloat = -(figureSize * AppStyle.Recap.pixelTrimBottom)
        let captionGap: CGFloat = between(metrics.captionGap, metrics.topCaptionGap)
        let columnWidth: CGFloat = width - metrics.margin * 2
        let columnY: CGFloat = height * between(Card.bodyTopShare, Card.topBodyTopShare)
        let footerY: CGFloat = height - metrics.bandHeight
        ZStack(alignment: .topLeading) {
            AppColors.Recap.paper

            // The artwork keeps its size. The strip showing it gets shorter,
            // from the top, so the rows that slide stay in view.
            YearRecapPatternView(
                recap: recap,
                pattern: YearRecapPattern(
                    seed: recap.patternSeed,
                    firstRowHeight: Card.patternFirstRow,
                    shiftScale: Card.patternShiftScale
                )
            )
            .frame(width: width, height: height * Card.patternHeightShare)
            .frame(width: width, height: seam, alignment: .bottom)
            .clipped()

            Text(verbatim: YearRecapCopy.title(year: recap.year))
                .font(metrics.label)
                .foregroundStyle(AppColors.Recap.paper)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, metrics.labelPaddingHorizontal)
                .padding(.top, metrics.labelPaddingTop)
                .padding(.bottom, metrics.labelPaddingBottom)
                .frame(height: metrics.labelHeight)
                .background(AppColors.Recap.ink)
                .offset(x: metrics.margin, y: labelY)

            YearRecapStamp(
                size: stampSize,
                shadowRadius: metrics.stampShadowRadius,
                shadowOffset: metrics.stampShadowOffset
            )
            .offset(x: stampX, y: stampY)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline, spacing: metrics.figureUnitGap) {
                    Text(verbatim: figure.value)
                        .font(AppStyle.Recap.pixelFigure(figureSize, tracking: -0.045))
                    Text(verbatim: figure.unit)
                        .font(AppStyle.Recap.pixelFigure(unitSize, tracking: 0.03))
                }
                .foregroundStyle(AppColors.Recap.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, figureTrimTop)
                .padding(.bottom, figureTrimBottom)

                caption(metrics)
                    .padding(.top, captionGap)
                    .padding(.bottom, metrics.topRowsGap)

                ForEach(Array(recap.topItems.enumerated()), id: \.element.id) { index, item in
                    let arrived: Double = arrival(ofRow: index)
                    let rise: CGFloat = metrics.topRowHeight * AppStyle.Recap.morphRowRise * CGFloat(1 - arrived)
                    Group {
                        if index > 0 {
                            Rectangle()
                                .fill(AppColors.Recap.hairline)
                                .frame(height: metrics.topHairline)
                        }
                        YearRecapTopRow(recap: recap, item: item, metrics: metrics, rank: index + 1)
                    }
                    .opacity(arrived)
                    .offset(y: rise)
                }
            }
            .frame(width: columnWidth, alignment: .leading)
            .offset(x: metrics.margin, y: columnY)

            YearRecapCardFooter(metrics: metrics)
                .frame(width: width)
                .offset(y: footerY)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenSummary)
    }

    /// The card read aloud: its title, the total, and whichever caption shows.
    private var spokenSummary: String {
        let caption: String = progress < 0.5
            ? YearRecapCopy.shareCaption(year: recap.year)
            : YearRecapCopy.topCaption(year: recap.year)
        return "\(YearRecapCopy.title(year: recap.year)). \(YearRecapCopy.size(recap.headlineBytes)) " + caption
    }
}

/// Two views in the same place, taking a height part-way between the first's
/// and the second's. The share card's caption changes from one to the other,
/// and what is under it moves down smoothly as it does.
private struct YearRecapCaptionBlend: Layout {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = ProposedViewSize(width: proposal.width, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(offered) }
        guard let first = sizes.first, let last = sizes.last else { return .zero }
        return CGSize(
            width: proposal.width ?? max(first.width, last.width),
            height: first.height + (last.height - first.height) * progress
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(
                at: bounds.origin, anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: nil)
            )
        }
    }
}

/// One card or the other.
struct YearRecapShareCardView: View {
    let recap: YearRecap
    let kind: YearRecapShareCardKind
    let width: CGFloat

    var body: some View {
        switch kind {
        case .total: YearRecapShareCard(recap: recap, width: width)
        case .top: YearRecapTopCard(recap: recap, width: width)
        }
    }
}

/// Turns the card into a picture, at the size it is shared at.
enum YearRecapShareImage {
    static func render(_ recap: YearRecap, kind: YearRecapShareCardKind = .total) -> NSImage? {
        let scale = AppStyle.Recap.exportScale
        let size = CGSize(
            width: AppStyle.Recap.exportSize.width / scale,
            height: AppStyle.Recap.exportSize.height / scale
        )
        let renderer = ImageRenderer(content: YearRecapShareCardView(recap: recap, kind: kind, width: size.width))
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        // Drawn into a bitmap of exactly the export size. The renderer's own
        // image follows the display it is made on, and on one that is not
        // Retina it came out at half the size: 540 by 675.
        let pixels = AppStyle.Recap.exportSize
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8,
                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        renderer.render(rasterizationScale: scale) { _, draw in draw(context) }
        guard let drawn = context.makeImage() else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: drawn)
        bitmap.size = size
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }

    static func pngData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    @discardableResult
    static func copy(_ image: NSImage, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([image])
    }

    /// X's compose page takes text and no picture, so the picture goes to the
    /// clipboard first and the user pastes it. The post ends with Purge's
    /// website, so a reader has somewhere to go. The address is part of the
    /// text, set apart by empty lines. Handed to X on its own, X would put it
    /// straight after the sentence with only a space between.
    static func postURL(text: String) -> URL? {
        var components = URLComponents(string: "https://x.com/intent/post")
        let lineBreaks = String(repeating: "\n", count: postBlankLines + 1)
        components?.queryItems = [
            URLQueryItem(name: "text", value: "\(text)\(lineBreaks)https://\(YearRecapCopy.address)"),
        ]
        return components?.url
    }

    /// Empty lines between the post's sentence and the website.
    static let postBlankLines = 2
}

// MARK: - Share screen

struct YearRecapShareScreen: View {
    let recap: YearRecap
    let metrics: AppStyle.Recap.Metrics

    @State private var didCopy = false
    /// The card showing, which is the one the buttons share.
    @State private var kind: YearRecapShareCardKind
    @Namespace private var outline
    @State private var showsPasteNote: Bool
    /// The card arriving, the title typing and the rest following, each 0 to 1.
    @State private var cardArrived: Double
    @State private var typed: Double
    @State private var settled: Double
    private let playsIn: Bool
    /// Starts the recap again from its cover.
    private let onReplay: () -> Void

    /// - Parameters:
    ///   - playsIn: `true` brings the card up into place, types the title and
    ///     then shows the rest. `false` shows the screen whole.
    ///   - showsPasteNote: `true` draws the paste instruction from the
    ///     start, for tests and screenshots.
    init(
        recap: YearRecap, metrics: AppStyle.Recap.Metrics, playsIn: Bool = false, showsPasteNote: Bool = false,
        startingWith: YearRecapShareCardKind = .total,
        onReplay: @escaping () -> Void = {}
    ) {
        self.onReplay = onReplay
        _kind = State(initialValue: startingWith)
        self.recap = recap
        self.metrics = metrics
        self.playsIn = playsIn
        _showsPasteNote = State(initialValue: showsPasteNote)
        let start: Double = playsIn ? 0 : 1
        _cardArrived = State(initialValue: start)
        _typed = State(initialValue: start)
        _settled = State(initialValue: start)
    }

    /// The card comes up into the place the mosaic held, like a print being
    /// handed over. Then the title types and the words and buttons follow.
    private func playIn() {
        guard playsIn else { return }
        let title = String(localized: "Share your year.")
        let typing = min(AppStyle.Recap.typingLongest, Double(title.count) * AppStyle.Recap.typingPerCharacter)
        let wait = AppStyle.Recap.wordsLeaveDuration
        let curve = AppStyle.Recap.fillCurve
        recapAnimated(
            after: wait, .timingCurve(curve.x1, curve.y1, curve.x2, curve.y2, duration: AppStyle.Recap.cardArrives)
        ) { cardArrived = 1 }
        let typeAt = wait + AppStyle.Recap.cardArrives * AppStyle.Recap.settleAfterTyping
        recapAnimated(after: typeAt, .linear(duration: typing)) { typed = 1 }
        recapAnimated(
            after: typeAt + typing * AppStyle.Recap.settleAfterTyping, .easeInOut(duration: AppStyle.Recap.settleDuration)
        ) { settled = 1 }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            // One card, which rearranges itself between the two.
            YearRecapMorphCard(recap: recap, width: metrics.shareCardWidth, progress: kind == .top ? 1 : 0)
                // The picture that is saved is always laid out left to right,
                // so the card on screen is too, and the two match.
                .environment(\.layoutDirection, .leftToRight)
                .shadow(
                    color: AppColors.Recap.cardShadow,
                    radius: metrics.cardShadowRadius, x: 0, y: metrics.cardShadowOffset
                )
                .frame(width: metrics.shareCardAreaWidth)
                .padding(.leading, metrics.shareCardLeading)
                .opacity(min(1, cardArrived * 2))
                .scaleEffect(AppStyle.Recap.Metrics.cardArrivesFrom + (1 - AppStyle.Recap.Metrics.cardArrivesFrom) * cardArrived)
                .offset(y: metrics.cardRise * (1 - cardArrived))

            // The column sits in the middle of the room beside the card, with as
            // much space between it and the card as between it and the edge.
            panel
                .frame(maxWidth: .infinity)
                .padding(.leading, -(metrics.shareCardAreaWidth - metrics.shareCardWidth) / 2)
        }
        .frame(width: AppStyle.Recap.sheetWidth, height: metrics.height)
        .onAppear(perform: playIn)
    }

    private var panel: some View {
        // One column, as wide as the row of buttons. The title and the words
        // above keep to that width, and the link below is centred in it.
        YearRecapShareColumn {
            // The whole title is in full ink, so all of it is the punchline.
            YearRecapTypedHeadline(
                marked: "**\(String(localized: "Share your year."))**",
                style: metrics.shareTitle, smallStyle: metrics.shareTitle,
                width: metrics.sharePanelTextWidth, reveal: typed
            )
            .accessibilityAddTraits(.isHeader)

            Text(YearRecapCopy.gluingLastWords(String(localized: "The pattern is yours, drawn from your year. Each band is something you cleared, and the wider the band, the more it was. Made on this Mac. Nothing is uploaded.")))
                .font(metrics.shareText)
                .foregroundStyle(AppColors.Recap.secondary)
                .lineSpacing(metrics.subLineGap)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, metrics.sharePanelTextGap)
                .opacity(settled)

            if recap.offersTopCard {
                // Both cards as small pictures, the chosen one outlined, so
                // the user sees what each shares before sharing it.
                HStack(alignment: .top, spacing: metrics.thumbGap) {
                    thumb(.total, YearRecapCopy.totalCardName)
                    thumb(.top, YearRecapCopy.topCardName(recap.topItems.count))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, metrics.thumbsAbove)
                .opacity(settled)
            }

            Group {
                // One lead and two in support: sharing is the dark button, copying
                // is light, and saving the file is an icon. This row sets the
                // column's width.
                HStack(spacing: metrics.shareButtonGap) {
                    // X's mark beside the words, white on dark, like X's own share buttons.
                    Button(action: post) {
                        HStack(spacing: metrics.xLogoGap) {
                            Image("RecapXLogo")
                                .renderingMode(.template)
                                .resizable()
                                .scaledToFit()
                                .frame(width: metrics.xLogo, height: metrics.xLogo)
                                .accessibilityHidden(true)
                            Text("Share on X")
                                .fixedSize()
                        }
                    }
                    .buttonStyle(.purge(.primary))
                    // Both labels are laid out and one shows, so the button, and
                    // with it the column, keeps its width when the label changes.
                    Button(action: copy) {
                        ZStack {
                            Text("Copy image").opacity(didCopy ? 0 : 1)
                            Text("Copied").opacity(didCopy ? 1 : 0)
                        }
                    }
                    .buttonStyle(.purge(.secondary))
                    .accessibilityLabel(didCopy ? String(localized: "Copied") : String(localized: "Copy image"))
                    Button(action: save) {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: metrics.saveGlyph, weight: .bold))
                    }
                    .buttonStyle(.purge(.secondary, width: .square))
                    .help("Save image")
                    .accessibilityLabel("Save image")
                }
                .padding(.top, metrics.shareActionsGap)
                .opacity(settled)
                .layoutValue(key: YearRecapShareColumn.SetsWidth.self, value: true)
            }

            Group {
                Button(action: onReplay) {
                    HStack(spacing: metrics.shareNoteIconGap) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: metrics.shareNote.size, weight: .semibold))
                            .accessibilityHidden(true)
                        Text("Watch again")
                            .font(metrics.replay)
                    }
                    .foregroundStyle(AppColors.Recap.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Centred in the column.
                .frame(maxWidth: .infinity)
                .padding(.top, metrics.replayGap)
                .opacity(settled)
            }
        }
        // What to do next, in a box of its own under the column. It hangs
        // below without taking room, so the column is centred on the page
        // whether the note is showing or not.
        .overlay(alignment: .bottom) {
            HStack(alignment: .firstTextBaseline, spacing: metrics.shareNoteIconGap) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: metrics.shareNote.size, weight: .medium))
                    .accessibilityHidden(true)
                Text("Image copied. Press ⌘V in your post to add it.")
                    .font(metrics.shareNote)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(AppColors.Recap.ink)
            .padding(.vertical, metrics.shareNotePaddingVertical)
            .padding(.horizontal, metrics.shareNotePaddingHorizontal)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.Recap.panel)
            .opacity(showsPasteNote ? 1 : 0)
            .accessibilityHidden(!showsPasteNote)
            .alignmentGuide(.bottom) { $0[.top] - metrics.shareNoteGap }
        }
    }

    private func thumb(_ which: YearRecapShareCardKind, _ name: String) -> some View {
        let chosen = kind == which
        return Button {
            withAnimation(.timingCurve(0.5, 0, 0.12, 1, duration: AppStyle.Recap.morphDuration)) { kind = which }
        } label: {
            VStack(spacing: metrics.thumbLabelGap) {
                YearRecapShareCardView(recap: recap, kind: which, width: metrics.thumbWidth)
                    .overlay(Rectangle().strokeBorder(AppColors.Recap.hairline, lineWidth: metrics.thumbEdge))
                    .padding(metrics.thumbOutlineGap + metrics.thumbOutline)
                    // One outline for the pair. It belongs to whichever is
                    // chosen, and slides across when that changes.
                    .overlay {
                        if chosen {
                            Rectangle()
                                .strokeBorder(AppColors.Recap.ink, lineWidth: metrics.thumbOutline)
                                .matchedGeometryEffect(id: "chosen", in: outline)
                        }
                    }
                // Both weights are laid out and one shows. Changing the weight
                // of one piece of text mid-animation changes its width, and the
                // name was squeezed and cut short while the outline slid.
                ZStack {
                    Text(verbatim: name)
                        .font(metrics.thumbLabel.weight(.medium))
                        .foregroundStyle(AppColors.Recap.secondary)
                        .opacity(chosen ? 0 : 1)
                    Text(verbatim: name)
                        .font(metrics.thumbLabel.weight(.semibold))
                        .foregroundStyle(AppColors.Recap.ink)
                        .opacity(chosen ? 1 : 0)
                }
                .lineLimit(1)
                .fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func copy() {
        guard let image = YearRecapShareImage.render(recap, kind: kind), YearRecapShareImage.copy(image) else { return }
        didCopy = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            didCopy = false
        }
    }

    private func save() {
        guard let image = YearRecapShareImage.render(recap, kind: kind), let data = YearRecapShareImage.pngData(image) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "The picture could not be made.")
            alert.runModal()
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(YearRecapCopy.title(year: recap.year)).png"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            // A folder that can't be written to, or a full disk.
            NSAlert(error: error).runModal()
        }
    }

    private func post() {
        guard let image = YearRecapShareImage.render(recap, kind: kind), YearRecapShareImage.copy(image),
              let url = YearRecapShareImage.postURL(text: YearRecapCopy.postText(recap)) else { return }
        // X's compose page can't be handed a picture, so the user pastes it.
        // The note shows for a moment before the browser comes forward, or it
        // would never be read.
        showsPasteNote = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            NSWorkspace.shared.open(url)
        }
    }
}

/// A column whose width is set by one of its views, the one marked with
/// `SetsWidth`. Every view is offered that width and they are stacked from the
/// top, leading edges together. On the share screen the row of buttons sets
/// it, so the words above wrap to the buttons' width.
private struct YearRecapShareColumn: Layout {
    struct SetsWidth: LayoutValueKey {
        static let defaultValue = false
    }

    private func width(_ subviews: Subviews) -> CGFloat {
        subviews.first { $0[SetsWidth.self] }?.sizeThatFits(.unspecified).width
            ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(subviews)
        let height = subviews.reduce(0) { $0 + $1.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = width(subviews)
        var top = bounds.minY
        for subview in subviews {
            let offered = ProposedViewSize(width: width, height: nil)
            subview.place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading, proposal: offered)
            top += subview.sizeThatFits(offered).height
        }
    }
}

// MARK: - Entry rows

/// The recap's row in Cleaning history, one file per year. It opens the recap.
struct YearRecapFileRow: View {
    let recap: YearRecap
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: AppStyle.Spacing.small) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: AppStyle.Row.sfSymbolPointSize, weight: .regular))
                    .foregroundStyle(AppColors.textSecondary)
                    .frame(width: AppStyle.Row.listIconFrameSize, height: AppStyle.Row.listIconFrameSize)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                    Text(verbatim: YearRecapCopy.title(year: recap.year))
                        .font(AppStyle.Typography.rowTitle)
                        .foregroundStyle(AppColors.textPrimary)
                    Text(YearRecapCopy.tagline)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: formatBytes(recap.headlineBytes))
                    .font(AppStyle.Typography.metadata.numbers)
                    .monospacedDigit()
                    .foregroundStyle(AppColors.textSecondary)

                Image(systemName: "chevron.right")
                    .font(.system(size: AppStyle.Typography.metadata.size, weight: .semibold))
                    .foregroundStyle(AppColors.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, AppStyle.Spacing.medium)
            .padding(.vertical, AppStyle.Spacing.small)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Open \(YearRecapCopy.title(year: recap.year)), your year of cleaning"))
    }
}
