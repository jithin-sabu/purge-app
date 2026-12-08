import AppKit
import SwiftUI

// The drawn parts of the year recap: the stripe pattern, the mosaic, the day
// graph, the stamp and the Purge mark.

extension YearRecap {
    /// The colour a band is drawn in. Buckets keep the colour their category has
    /// in Overview, and named bands take the rest of the palette by rank.
    func bandColor(_ band: Band) -> AppColors.Recap.BandColor {
        switch band.kind {
        case .apps: return AppColors.Recap.apps
        case .largeFiles: return AppColors.Recap.largeFiles
        case .leftovers: return AppColors.Recap.leftovers
        case .otherCaches: return AppColors.Recap.otherCaches
        case .named:
            let palette = AppColors.Recap.named
            // The pattern's named bands are the first of `named`, so a row
            // too small for a band still gets a colour of its own.
            let rank: Int
            if let index = named.firstIndex(where: { (other: Band) -> Bool in other.id == band.id }) {
                rank = index
            } else {
                let namedBands: [Band] = bands.filter { (other: Band) -> Bool in other.kind == .named }
                rank = namedBands.firstIndex(where: { (other: Band) -> Bool in other.id == band.id }) ?? 0
            }
            return palette[rank % palette.count]
        }
    }
}

/// The fold across a band: lighter at the top and darker at the bottom, so rows
/// of the same colour read as separate strips.
private let recapFold = Gradient(stops: [
    .init(color: AppColors.Recap.foldLight, location: 0),
    .init(color: AppColors.Recap.foldLight.opacity(0), location: 0.45),
    .init(color: AppColors.Recap.foldDark, location: 1),
])

// MARK: - Pattern

/// The cover artwork. Each band's width is the user's share of what they
/// cleared, and each row slides the bands sideways by its own amount.
///
/// `open` slides the rows off the page, odd rows one way and even rows the
/// other, each starting a moment after the one above: the cover being unzipped.
/// It animates, so the view takes part in SwiftUI's animations itself.
struct YearRecapPatternView: View, Animatable {
    let recap: YearRecap
    let pattern: YearRecapPattern
    /// 0 is closed, 1 is every row gone.
    var open: Double = 0
    /// Seconds the rows have been drifting. Each slides sideways at its own
    /// slow speed, odd rows one way and even rows the other, and wraps round.
    var drift: Double = 0

    /// How far a row has drifted after `seconds`, as a share of the width.
    static func driftShift(row index: Int, seconds: Double) -> Double {
        let speed = AppStyle.Recap.coverDriftSpeed + Double(index) * AppStyle.Recap.coverDriftStep
        return (index.isMultiple(of: 2) ? -1.0 : 1.0) * speed * seconds
    }

    var animatableData: Double {
        get { open }
        set { open = newValue }
    }

    /// How far a row has gone, 0 to 1. Lower rows start later.
    private func progress(ofRow index: Int) -> Double {
        let stagger = AppStyle.Recap.unzipStagger
        let span = 1 + Double(max(0, pattern.rows.count - 1)) * stagger
        return min(1, max(0, open * span - Double(index) * stagger))
    }

    var body: some View {
        Canvas { canvas, size in
            let total = recap.bands.reduce(0) { $0 + Double($1.bytes) }
            guard total > 0 else { return }
            var top = 0.0
            for (index, row) in pattern.rows.enumerated() {
                let rowHeight = row.height * size.height
                // The row is drawn in place and clipped to its own strip, and
                // the strip is what slides, so the bands that wrap round do not
                // follow it back in from the other side.
                let slide = progress(ofRow: index) * (index.isMultiple(of: 2) ? -1.0 : 1.0) * 1.02
                var context = canvas
                context.translateBy(x: slide * size.width, y: 0)
                context.clip(to: Path(CGRect(x: 0, y: top, width: size.width, height: rowHeight + 0.5)))
                // A hair taller than its share, so no seam shows between rows.
                let rowRect = CGRect(x: 0, y: top, width: size.width, height: rowHeight + 0.5)
                // The row's own slide and its drift, brought back into one width.
                let drifted = row.shift + Self.driftShift(row: index, seconds: drift)
                let shift = drifted - drifted.rounded(.down)
                var edge = 0.0
                for band in recap.bands {
                    let width = Double(band.bytes) / total
                    let fill = recap.bandColor(band).fill
                    // The bands wrap, so each is drawn where it lands and once
                    // more a full width to either side.
                    for wrap in [-1.0, 0.0, 1.0] {
                        let x = (edge + shift + wrap) * size.width
                        let rect = CGRect(x: x, y: top, width: width * size.width + 0.5, height: rowHeight + 0.5)
                        guard rect.maxX > 0, rect.minX < size.width else { continue }
                        context.fill(Path(rect), with: .color(fill))
                    }
                    edge += width
                }
                context.fill(
                    Path(rowRect),
                    with: .linearGradient(
                        recapFold,
                        startPoint: CGPoint(x: 0, y: rowRect.minY),
                        endPoint: CGPoint(x: 0, y: rowRect.maxY)
                    )
                )
                top += rowHeight
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

// MARK: - Mosaic

/// The same bands as blocks, beside each fact. The fact's own block is drawn in
/// full and the rest fade back.
struct YearRecapMosaic: View {
    let recap: YearRecap
    /// Band ids to draw in full. `nil` draws every band in full.
    let litBandIDs: [String]?
    /// A name with no band of its own, marked out inside "Other caches". That
    /// block then fades back like the rest and only the marked part is in full.
    var carved: YearRecap.RepeatOffender?
    /// How full each band's block is, 0 to 1, by band id, while the mosaic
    /// fills up beside the count. A band left out is full.
    var fills: [String: Double] = [:]
    let metrics: AppStyle.Recap.Metrics

    var body: some View {
        GeometryReader { proxy in
            let items = recap.bands.map { TreemapItem(id: $0.id, weight: Double($0.bytes)) }
            let tiles = TreemapLayout.squarify(items, in: CGRect(origin: .zero, size: proxy.size))
            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    if let band = recap.bands.first(where: { $0.id == tile.id }) {
                        let holdsCarved = carved != nil && band.kind == .otherCaches
                        let fill = fills[band.id] ?? 1
                        ZStack(alignment: .bottom) {
                            if fill < 1 {
                                // The block's place, empty, with the same seam.
                                Rectangle()
                                    .fill(AppColors.Recap.emptyBlock)
                                    .overlay(Rectangle().strokeBorder(AppColors.Recap.paper, lineWidth: metrics.mosaicSeam))
                            }
                            block(
                                band, isLit: !holdsCarved && (litBandIDs?.contains(band.id) ?? true),
                                keepsLabel: holdsCarved, showsLabel: fill >= AppStyle.Recap.fillLabelFrom
                            )
                            // It fills from the bottom, like a level rising.
                            .mask(alignment: .bottom) {
                                Rectangle().frame(height: tile.rect.height * fill)
                            }
                        }
                            .frame(width: tile.rect.width, height: tile.rect.height)
                            .offset(x: tile.rect.minX, y: tile.rect.minY)
                    }
                }
                if let carved,
                   let band = recap.bands.first(where: { $0.kind == .otherCaches }),
                   let tile = tiles.first(where: { $0.id == band.id }) {
                    let rect = carvedRect(carved, in: band, tile: tile.rect)
                    carvedBlock(carved)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .transition(.opacity)
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// The marked part sits in the block's bottom leading corner, the same
    /// shape as the block, with the name's share of its area.
    private func carvedRect(_ carved: YearRecap.RepeatOffender, in band: YearRecap.Band, tile: CGRect) -> CGRect {
        let share = band.bytes > 0 ? Double(carved.bytes) / Double(band.bytes) : 0
        let side = min(AppStyle.Recap.Metrics.carvedLargestShare, CGFloat(share.squareRoot()))
        let width = min(tile.width, max(metrics.carvedMinWidth, tile.width * side))
        let height = min(tile.height, max(metrics.carvedMinHeight, tile.height * side))
        return CGRect(x: tile.minX, y: tile.maxY - height, width: width, height: height)
    }

    private func carvedBlock(_ carved: YearRecap.RepeatOffender) -> some View {
        let color = AppColors.Recap.carved
        return Rectangle()
            .fill(color.fill)
            .overlay(LinearGradient(gradient: recapFold, startPoint: .top, endPoint: .bottom))
            .overlay(Rectangle().strokeBorder(AppColors.Recap.paper, lineWidth: metrics.mosaicSeam))
            .overlay(alignment: .topLeading) {
                Text(verbatim: carved.name)
                    .font(metrics.mosaicLabel)
                    .foregroundStyle(color.usesDarkLabel ? AppColors.Recap.labelOnPaleBand : AppColors.Recap.labelOnDarkBand)
                    .lineLimit(1)
                    .padding(.leading, metrics.mosaicLabelLeading)
                    .padding(.trailing, metrics.mosaicLabelLeading)
                    .padding(.top, metrics.mosaicLabelTop)
            }
            .clipped()
    }

    private func block(_ band: YearRecap.Band, isLit: Bool, keepsLabel: Bool = false, showsLabel: Bool = true) -> some View {
        let color = recap.bandColor(band)
        return Rectangle()
            .fill(color.fill)
            .overlay(LinearGradient(gradient: recapFold, startPoint: .top, endPoint: .bottom))
            .opacity(isLit ? 1 : AppStyle.Recap.Metrics.mosaicDimOpacity)
            .overlay(Rectangle().strokeBorder(AppColors.Recap.paper, lineWidth: metrics.mosaicSeam))
            .overlay(alignment: .topLeading) {
                Text(verbatim: YearRecapCopy.bandName(band))
                    .font(metrics.mosaicLabel)
                    .foregroundStyle(
                        keepsLabel ? AppColors.Recap.secondary
                            : color.usesDarkLabel ? AppColors.Recap.labelOnPaleBand : AppColors.Recap.labelOnDarkBand
                    )
                    .lineLimit(1)
                    .padding(.leading, metrics.mosaicLabelLeading)
                    .padding(.top, metrics.mosaicLabelTop)
                    .opacity(showsLabel && (isLit || keepsLabel) ? 1 : 0)
            }
            .clipped()
    }
}

/// When each block of the mosaic fills as the year's total counts up. A block
/// starts when the count reaches its share of the total, largest first, so the
/// picture and the number climb together.
nonisolated struct YearRecapFillSchedule {
    private struct Slot {
        let id: String
        let start: Double
        let length: Double
    }

    private let slots: [Slot]
    /// From the first block starting to the last one full, in seconds.
    let duration: Double

    init(recap: YearRecap, pacing: YearRecapCountPacing) {
        let total = Double(recap.bands.reduce(0) { $0 + $1.bytes })
        var before = 0.0
        var slots: [Slot] = []
        for band in recap.bands where total > 0 {
            let share = Double(band.bytes) / total
            let start = pacing.time(reaching: before * pacing.total)
            let end = pacing.time(reaching: min(1, before + share) * pacing.total)
            let length = max((end - start) * AppStyle.Recap.fillShare, AppStyle.Recap.fillShortest)
            slots.append(Slot(id: band.id, start: start, length: length))
            before += share
        }
        self.slots = slots
        duration = max(pacing.duration, slots.map { $0.start + $0.length }.max() ?? 0)
    }

    /// How full each band's block is `time` seconds in, 0 to 1, by band id.
    func fills(at time: Double) -> [String: Double] {
        var fills: [String: Double] = [:]
        for slot in slots {
            let along = slot.length > 0 ? (time - slot.start) / slot.length : 1
            fills[slot.id] = Self.eased(min(1, max(0, along)))
        }
        return fills
    }

    /// The fill curve at `x`, 0 to 1: a cubic Bezier, solved for its
    /// parameter by halving, since the curve never doubles back in time.
    static func eased(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let curve = AppStyle.Recap.fillCurve
        func point(_ t: Double, _ a: Double, _ b: Double) -> Double {
            3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t
        }
        var low = 0.0
        var high = 1.0
        var t = x
        for _ in 0..<30 {
            t = (low + high) / 2
            if point(t, curve.x1, curve.x2) < x { low = t } else { high = t }
        }
        return point(t, curve.y1, curve.y2)
    }
}

/// The mosaic filling up as the year's total counts: `progress` runs 0 to 1
/// over the schedule, which says how full each block is at that moment.
struct YearRecapBuildingMosaic: View, Animatable {
    let recap: YearRecap
    let litBandIDs: [String]?
    var carved: YearRecap.RepeatOffender?
    var progress: Double
    let schedule: YearRecapFillSchedule
    let metrics: AppStyle.Recap.Metrics

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        YearRecapMosaic(
            recap: recap, litBandIDs: litBandIDs, carved: carved,
            fills: progress >= 1 ? [:] : schedule.fills(at: progress * schedule.duration),
            metrics: metrics
        )
    }
}

// MARK: - Day graph

/// One square per clean, a row per weekday, on a faint panel that fills the same
/// block the mosaic does. The busiest day's row is drawn in colour.
///
/// It can play in: `grown` fills every row from its leading edge, column by
/// column, so the short days finish first and the busiest, in its colour from
/// the first square, keeps going.
struct YearRecapDayGraph: View, Animatable {
    let day: YearRecap.BusiestDay
    let metrics: AppStyle.Recap.Metrics
    var calendar: Calendar = .current
    var locale: Locale = .current
    /// How far the rows have filled, 0 to 1.
    var grown: Double = 1
    /// Seconds into the light that runs along the busiest row. Past its end,
    /// or before its start, nothing is lit.
    var shine: Double = 0

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(grown, shine) }
        set {
            grown = newValue.first
            shine = newValue.second
        }
    }

    /// How long the light takes to cross a row of `squares` and die away.
    static func shineDuration(squares: Int) -> Double {
        Double(squares) * AppStyle.Recap.shineColumnDelay
            + Double(AppStyle.Recap.dayRowDepth) * AppStyle.Recap.shineLineDelay
            + AppStyle.Recap.shineLength
    }

    /// How lit one square is, 0 to 1: it rises and falls as the light passes.
    private func lit(column: Int, line: Int) -> Double {
        guard shine > 0 else { return 0 }
        let along = (shine - Double(column) * AppStyle.Recap.shineColumnDelay
            - Double(line) * AppStyle.Recap.shineLineDelay) / AppStyle.Recap.shineLength
        return along <= 0 || along >= 1 ? 0 : sin(along * .pi)
    }

    var body: some View {
        let layout = markLayout
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(weekdays.enumerated()), id: \.element) { index, weekday in
                if index > 0 {
                    Spacer(minLength: 0)
                }
                HStack(alignment: .center, spacing: 0) {
                    Text(verbatim: YearRecapCopy.shortWeekdayName(weekday, calendar: calendar, locale: locale))
                        .font(metrics.dayLabel)
                        .foregroundStyle(AppColors.Recap.ink)
                        .lineLimit(1)
                        .frame(width: metrics.dayLabelWidth, alignment: .leading)
                    marks(count: day.cleansByWeekday[weekday - 1], isBusiest: weekday == day.weekday, layout: layout)
                }
            }
        }
        .padding(.vertical, metrics.dayPanelPaddingVertical)
        .padding(.horizontal, metrics.dayPanelPaddingHorizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppColors.Recap.panel.opacity(AppStyle.Recap.Metrics.dayPanelOpacity))
        .accessibilityHidden(true)
    }

    /// The week in the user's order: Monday first in most places, Sunday in some.
    private var weekdays: [Int] {
        let first = calendar.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    private struct MarkLayout {
        let depth: Int
        let side: CGFloat
    }

    /// The largest square that lets the longest row fit, trying one, two and
    /// three squares deep. A year with few cleans gets big squares, not a
    /// small graph in a corner.
    private var markLayout: MarkLayout {
        let longest = max(1, day.cleansByWeekday.max() ?? 1)
        var best = MarkLayout(depth: 1, side: 0)
        for depth in 1...AppStyle.Recap.dayRowDepth {
            let columns = CGFloat((longest + depth - 1) / depth)
            let byWidth = metrics.dayMarksWidth / columns - metrics.dayMarkGap
            let byHeight = (metrics.dayRowHeight - CGFloat(depth - 1) * metrics.dayMarkGap) / CGFloat(depth)
            let side = min(byWidth, byHeight)
            if side > best.side {
                best = MarkLayout(depth: depth, side: side)
            }
        }
        return best
    }

    private func marks(count: Int, isBusiest: Bool, layout: MarkLayout) -> some View {
        let pitch = layout.side + metrics.dayMarkGap
        let columns = (count + layout.depth - 1) / max(1, layout.depth)
        // Every row fills at the same pace, measured against the longest one.
        let longest = max(1, day.cleansByWeekday.max() ?? 1)
        let filledSquares = grown >= 1 ? longest : Int((Double(longest) * max(0, grown)).rounded(.down))
        // Room round the squares, so one that swells is not cut off at the edge.
        let margin = layout.side * AppStyle.Recap.shineSwell
        return Canvas { context, _ in
            for index in 0..<min(count, filledSquares) {
                let column = index / layout.depth
                let row = index % layout.depth
                let lit = isBusiest ? lit(column: column, line: row) : 0
                let swell = layout.side * AppStyle.Recap.shineSwell * lit / 2
                let rect = CGRect(
                    x: margin + CGFloat(column) * pitch, y: margin + CGFloat(row) * pitch,
                    width: layout.side, height: layout.side
                ).insetBy(dx: -swell, dy: -swell)
                context.fill(Path(rect), with: .color(isBusiest ? AppColors.Recap.highlight : AppColors.Recap.quietMark))
                if lit > 0 {
                    context.fill(
                        Path(rect),
                        with: .color(AppColors.Recap.shine.opacity(lit * AppStyle.Recap.shineStrength))
                    )
                }
                if isBusiest {
                    context.fill(
                        Path(rect),
                        with: .linearGradient(
                            recapFold,
                            startPoint: CGPoint(x: 0, y: rect.minY),
                            endPoint: CGPoint(x: 0, y: rect.maxY)
                        )
                    )
                }
            }
        }
        .frame(
            width: max(0, CGFloat(columns) * pitch - metrics.dayMarkGap) + margin * 2,
            height: CGFloat(layout.depth) * pitch - metrics.dayMarkGap + margin * 2,
            alignment: .topLeading
        )
        .padding(-margin)
        .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - Tally

/// One square per time something came back, in that thing's band colour.
///
/// It can count itself out: `shown` adds the squares one at a time.
struct YearRecapTally: View, Animatable {
    let count: Int
    let color: Color
    let metrics: AppStyle.Recap.Metrics
    /// How many of the squares are drawn, 0 to 1.
    var shown: Double = 1

    var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    var body: some View {
        let drawn = shown >= 1 ? count : Int((Double(count) * max(0, shown)).rounded(.down))
        let pitch = metrics.tallySquare + metrics.tallyGap
        let perRow = max(1, Int((metrics.tallyMaxWidth + metrics.tallyGap) / pitch))
        let rows = (count + perRow - 1) / perRow
        // The frame is sized for every square from the start, so nothing below
        // moves as they are added.
        Canvas { context, _ in
            for index in 0..<drawn {
                let rect = CGRect(
                    x: CGFloat(index % perRow) * pitch, y: CGFloat(index / perRow) * pitch,
                    width: metrics.tallySquare, height: metrics.tallySquare
                )
                context.fill(Path(rect), with: .color(color))
                context.fill(
                    Path(rect),
                    with: .linearGradient(
                        recapFold,
                        startPoint: CGPoint(x: 0, y: rect.minY),
                        endPoint: CGPoint(x: 0, y: rect.maxY)
                    )
                )
            }
        }
        .frame(
            width: CGFloat(min(count, perRow)) * pitch - metrics.tallyGap,
            height: CGFloat(max(1, rows)) * pitch - metrics.tallyGap,
            alignment: .topLeading
        )
        .accessibilityHidden(true)
    }
}

// MARK: - Stamp and mark

/// "Computed on your Mac. Nothing uploaded. 0 B uploaded." The artwork carries
/// its own tilt and perforated edge.
///
/// `peel` lifts one edge, as a sticker's edge lifts under a fingernail, and
/// `angle` says which edge: the one nearest the pointer. The part of the
/// stamp past a fold line is taken away, and its back is laid over the stamp
/// on the near side of the line. The back is shaded as a curl, dark where it
/// leaves the surface, bright along its crest, and it throws a shadow on the
/// stamp beneath it.
struct YearRecapStamp: View {
    let size: CGFloat
    let shadowRadius: CGFloat
    let shadowOffset: CGFloat
    /// How far the edge has lifted, 0 to 1.
    var peel: Double = 0
    /// Which way the lifted edge lies from the middle, in radians.
    var angle = YearRecapStampFold.restingAngle
    /// How strongly light catches the stamp, 0 to 1, and where on it the
    /// light falls. Under the pointer the surface brightens and the lettering
    /// glints, and it darkens a little further away, the way a glossy sticker
    /// does when it is tilted under a lamp.
    var gloss: Double = 0
    var light: UnitPoint = .center

    var body: some View {
        let fold = YearRecapStampFold(peel: peel, angle: angle)
        ZStack {
            Image("RecapStamp")
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .overlay {
                    if gloss > 0 {
                        YearRecapStampGloss(light: light, size: size, strength: gloss)
                    }
                }
                // The curl shades the stamp just inside the fold.
                .overlay {
                    if peel > 0 {
                        LinearGradient(
                            stops: [
                                .init(color: AppColors.Recap.stampCurlShade.opacity(0.75 * peel), location: 0),
                                .init(color: AppColors.Recap.stampCurlShade.opacity(0), location: 1),
                            ],
                            startPoint: fold.foldPoint, endPoint: fold.shadePoint
                        )
                        .mask(Image("RecapStamp").resizable())
                    }
                }
                .mask(YearRecapStampKept(fold: fold))
            if peel > 0 {
                // The flap is the stamp's own cut-out, turned over: the very
                // part that was taken away, perforated edge and all, mirrored
                // across the fold and shown from the back. Only what lands on
                // the near side of the fold is kept.
                YearRecapStampFlap(fold: fold)
                    .frame(width: size, height: size)
                    .shadow(
                        color: AppColors.Recap.stampShadow.opacity(min(1, peel * 1.6)),
                        radius: size * 0.05 * peel,
                        x: -fold.direction.x * size * 0.045 * peel,
                        y: -fold.direction.y * size * 0.045 * peel
                    )
                    .frame(width: size, height: size)
            }
        }
        .frame(width: size, height: size)
        // One picture, then one shadow. Without this every layer above casts a
        // shadow of its own, and the light on the stamp, a layer of white,
        // darkened the stamp beneath it.
        .compositingGroup()
        .shadow(color: AppColors.Recap.stampShadow, radius: shadowRadius, x: 0, y: shadowOffset)
        .accessibilityLabel(String(localized: "Computed on your Mac. Nothing uploaded."))
    }
}

/// The shine on the stamp's face under the pointer.
///
/// Laid on as plain white, a light is only a white film: it washes the
/// picture out and shows nothing of the surface. So none of these layers is
/// simply painted over the stamp. Each is blended into it, the way light and
/// a surface combine:
///
/// - the light itself is an overlay, so the lettering under it turns a
///   brighter, more saturated blue instead of a paler one;
/// - a small dodge at the very middle burns the ink toward white, the hot
///   point a gloss has;
/// - and a fine grain shows in the lit part only, as the coat on a sticker
///   shows its texture where the light rakes across it.
///
/// Nothing is darkened. The stamp away from the pointer is exactly as it is
/// with no pointer at all, so arriving over it changes only what is lit.
///
/// Each layer is cut to the stamp's shape before it is blended. Cutting them
/// together, as one group, would blend them with nothing and bring the white
/// film back.
struct YearRecapStampGloss: View {
    /// Where the pointer is on the stamp.
    let light: UnitPoint
    let size: CGFloat
    /// How much of it shows, 0 to 1.
    let strength: Double

    private func cut<Content: View>(_ content: Content) -> some View {
        content.mask(Image("RecapStamp").resizable())
    }

    var body: some View {
        ZStack {
            cut(RadialGradient(
                colors: [AppColors.Recap.stampGlossLight.opacity(strength), AppColors.Recap.stampGlossLight.opacity(0)],
                center: light, startRadius: 0, endRadius: size * 0.5
            ))
            .blendMode(.overlay)

            cut(RadialGradient(
                colors: [AppColors.Recap.stampGlossHot.opacity(strength), AppColors.Recap.stampGlossHot.opacity(0)],
                center: light, startRadius: 0, endRadius: size * 0.2
            ))
            .blendMode(.colorDodge)

            cut(
                YearRecapStampGrain()
                    .mask(RadialGradient(
                        colors: [.black.opacity(strength * 0.55), .black.opacity(0)],
                        center: light, startRadius: 0, endRadius: size * 0.46
                    ))
            )
            .blendMode(.softLight)
        }
        .allowsHitTesting(false)
    }
}

/// The fine grain of the stamp's coat: specks of light and dark, the same
/// every time. Drawn once and kept as a picture.
private struct YearRecapStampGrain: View {
    var body: some View {
        Canvas { context, size in
            var state: UInt32 = 20_260_000
            func next() -> Double {
                state = state &* 1_664_525 &+ 1_013_904_223
                return Double(state >> 8) / 16_777_216
            }
            let speck = max(1, size.width / 150)
            for _ in 0..<AppStyle.Recap.stampGrainSpecks {
                let rect = CGRect(x: next() * size.width, y: next() * size.height, width: speck, height: speck)
                let light = next() < 0.5
                context.fill(
                    Path(rect),
                    with: .color((light ? Color.white : Color.black).opacity(0.25 + next() * 0.45))
                )
            }
        }
        .drawingGroup()
    }
}

/// Where the stamp folds when its edge is peeled: a straight line across the
/// side nearest the pointer, further in the more it is peeled.
struct YearRecapStampFold: Equatable {
    var peel: Double
    /// Which way the peeled edge lies from the middle, in radians: 0 is
    /// trailing, a quarter turn is straight down. It is not kept within one
    /// turn. Going from one edge to another, it changes by the angle between
    /// them, so the peel travels round the rim and never jumps across.
    var angle: Double

    /// The edge that lifts when nothing says otherwise: lower trailing.
    static var restingAngle: Double { AppStyle.Recap.stampPeelAngle * .pi / 180 }

    /// The angle for a pointer at `offset` from the middle, written as the
    /// turn nearest to `current`, so the way there is the short way round.
    static func angle(toward offset: CGPoint, from current: Double) -> Double {
        let raw = atan2(Double(offset.y), Double(offset.x))
        let turns = ((current - raw) / (2 * .pi)).rounded()
        return raw + turns * 2 * .pi
    }

    /// How far to peel for a pointer `inward` of the edge, as a share of the
    /// radius: 0 on the edge, 1 at the middle.
    ///
    /// The lifted corner is held by the pointer. From the rim inward the peel
    /// is exactly what puts the corner's tip under the pointer, so it grows
    /// at the pointer's own pace and stops when the pointer stops. Close to
    /// the middle the corner is let go and lies back down, again by where the
    /// pointer is and not by a clock.
    static func peel(pointerInward inward: Double) -> Double {
        let inward = min(1, max(0, inward))
        let follow = AppStyle.Recap.stampPeelFollowUntil
        let flat = AppStyle.Recap.stampPeelFlatBy
        if inward <= follow { return inward / follow }
        let back = min(1, (inward - follow) / (flat - follow))
        return 1 - back * back * (3 - 2 * back)
    }

    /// One unit long, toward the peeled edge.
    var direction: CGPoint { CGPoint(x: cos(angle), y: sin(angle)) }

    /// The fold line's distance from the middle, as a share of the radius.
    var reach: Double { 1 - AppStyle.Recap.stampPeelDepth * min(1, max(0, peel)) }

    /// How far past the fold the flap reaches back, as a share of the radius.
    /// A little less than what was lifted, since the curl takes some up.
    var flapDepth: Double { (1 - reach) * AppStyle.Recap.stampFlapShare }

    private func point(_ distance: Double) -> UnitPoint {
        UnitPoint(x: 0.5 + direction.x * distance / 2, y: 0.5 + direction.y * distance / 2)
    }

    /// On the fold line, at the flap's tip, and where the curl's shade on the
    /// stamp runs out, as unit points for gradients.
    var foldPoint: UnitPoint { point(reach) }
    var tipPoint: UnitPoint { point(reach - flapDepth) }
    var shadePoint: UnitPoint { point(reach - flapDepth * 1.5) }
}

/// The fold moves as one thing: how far, and which way.
extension YearRecapStampFold {
    var animatable: AnimatablePair<Double, Double> {
        get { AnimatablePair(peel, angle) }
        set {
            peel = newValue.first
            angle = newValue.second
        }
    }
}

/// The stamp with the peeled part taken away: everything on the near side of
/// the fold line.
struct YearRecapStampKept: Shape {
    var fold: YearRecapStampFold

    var animatableData: AnimatablePair<Double, Double> {
        get { fold.animatable }
        set { fold.animatable = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard fold.peel > 0 else { return Path(rect) }
        let radius = min(rect.width, rect.height) / 2
        let d = fold.direction
        // A point on the line, and the line's own direction.
        let on = CGPoint(x: rect.midX + d.x * radius * fold.reach, y: rect.midY + d.y * radius * fold.reach)
        let along = CGPoint(x: -d.y, y: d.x)
        let far = radius * 4
        var path = Path()
        path.move(to: CGPoint(x: on.x + along.x * far, y: on.y + along.y * far))
        path.addLine(to: CGPoint(x: on.x - along.x * far, y: on.y - along.y * far))
        path.addLine(to: CGPoint(x: on.x - along.x * far - d.x * far, y: on.y - along.y * far - d.y * far))
        path.addLine(to: CGPoint(x: on.x + along.x * far - d.x * far, y: on.y + along.y * far - d.y * far))
        path.closeSubpath()
        return path
    }
}

/// The peeled part, turned over and laid back on the stamp.
///
/// It is drawn from the stamp's own picture, so its edge is the stamp's edge,
/// perforations and all: the picture is mirrored across the fold line and
/// used as a stencil, the stencil is cut off at the fold, and the back of the
/// sticker is painted through it. The turned part is drawn a little shorter
/// than what was lifted, since the curl takes some of it up.
struct YearRecapStampFlap: View, Animatable {
    var fold: YearRecapStampFold

    var animatableData: AnimatablePair<Double, Double> {
        get { fold.animatable }
        set { fold.animatable = newValue }
    }

    var body: some View {
        Canvas { context, size in
            guard fold.peel > 0, fold.reach < 1 else { return }
            let rect = CGRect(origin: .zero, size: size)
            let radius = min(size.width, size.height) / 2
            let centre = CGPoint(x: rect.midX, y: rect.midY)
            let d = fold.direction
            // A point `t` past the line, whose normal is `d`, lands `t * share` before it.
            let turn = 1 + AppStyle.Recap.stampFlapShare
            let k = (centre.x + d.x * radius * fold.reach) * d.x + (centre.y + d.y * radius * fold.reach) * d.y
            let mirror = CGAffineTransform(
                a: 1 - turn * d.x * d.x, b: -turn * d.x * d.y,
                c: -turn * d.x * d.y, d: 1 - turn * d.y * d.y,
                tx: turn * k * d.x, ty: turn * k * d.y
            )
            let stamp = context.resolve(Image("RecapStamp"))

            var flap = context
            // Nothing past the fold: that side has been lifted away.
            flap.clip(to: YearRecapStampKept(fold: fold).path(in: rect))
            flap.clipToLayer { layer in
                layer.concatenate(mirror)
                layer.draw(stamp, in: rect)
            }
            let onFold = CGPoint(x: centre.x + d.x * radius * fold.reach, y: centre.y + d.y * radius * fold.reach)
            let depth = radius * fold.flapDepth
            flap.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: AppColors.Recap.stampBackShade, location: 0),
                        .init(color: AppColors.Recap.stampBackLight, location: 0.22),
                        .init(color: AppColors.Recap.stampBack, location: 0.6),
                        .init(color: AppColors.Recap.stampBackDeep, location: 1),
                    ]),
                    startPoint: onFold,
                    endPoint: CGPoint(x: onFold.x - d.x * depth, y: onFold.y - d.y * depth)
                )
            )
        }
        .allowsHitTesting(false)
    }
}

/// The app's own icon, as the Dock shows it.
struct YearRecapAppIcon: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
