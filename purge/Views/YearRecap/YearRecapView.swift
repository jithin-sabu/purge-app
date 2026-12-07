import SwiftUI

/// The year recap, `2026.zip`: a cover, a screen per fact the year can support,
/// and a share screen. It reads like a slide show: a click or the right arrow
/// goes on, a click near the leading edge or the left arrow goes back, and Esc
/// closes it.
///
/// It has one look in both appearances, so the picture a user shares is the same
/// from every Mac.
struct YearRecapView: View {
    let recap: YearRecap
    /// The startup disk's size, for the line that compares the year to it.
    let diskBytes: Int64
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index: Int
    /// The stamp, clicked, comes forward large over a blurred page.
    @State private var showsStampLarge: Bool
    /// False until the user turns a page. The screen the recap opens on is
    /// shown whole. Screens arrived at afterwards play their way in.
    @State private var hasMoved = false
    /// The screen whose words are showing, and how far they are into leaving.
    @State private var wordsIndex: Int
    @State private var wordsLeaving: Double = 0
    /// The wait before the page turns itself.
    @State private var autoplay: Task<Void, Never>?
    /// The whole wait for the screen showing, how much of it has run, and
    /// when it last started running. Together they let the wait be paused.
    @State private var dwellTotal: Double = 0
    @State private var dwellSpent: Double = 0
    @State private var dwellResumed: Date?
    /// The page held down, and when the press began. Paused with Space.
    @State private var isHeld = false
    @State private var pressed: Date?
    @State private var pausedByKey = false
    /// Purge is not the app in front.
    @State private var appIsAway = false
    /// Opening on the cover, it zips itself shut: the rows come together, the
    /// plate arrives, and the stamp is pressed on.
    private let playsIntro: Bool
    @State private var coverArrived: Double
    @State private var coverPlateShown: Bool
    @State private var coverStampShown: Bool
    /// The rows have come together. Until then the page under the cover is
    /// kept blank, so the cover zips shut over plain paper and nothing of the
    /// first screen shows between the rows.
    @State private var coverClosed: Bool
    /// The band under the pointer on the cover.
    @State private var coverHover: YearRecapCoverHover?
    /// How far the stamp's edge has peeled up under the pointer, 0 to 1.
    @State private var stampPeel: Double = 0
    /// Which edge is lifted, as an angle from the stamp's middle to the pointer.
    @State private var stampPeelAngle = YearRecapStampFold.restingAngle
    /// The stamp will peel for the pointer. False from when the pointer has
    /// gone far enough in to flatten it until the pointer has left it.
    @State private var stampPeelArmed = true
    /// Light on the stamp's face under the pointer: how strong, and where,
    /// as a point on the stamp as the page sees it.
    @State private var stampGloss: Double = 0
    @State private var stampLightAt = UnitPoint.center
    /// The label's size, so it can be moved to the other side of the pointer.
    @State private var coverTipSize = CGSize.zero

    /// - Parameters:
    ///   - startingAt: The screen to open on. The cover, except in tests and
    ///     screenshots.
    ///   - stampLarge: `true` opens with the stamp brought forward, for the same.
    ///   - wordsLeaving: How far the words are into leaving, for the same.
    ///   - playsIntro: `true` zips the cover shut as the recap opens and keeps
    ///     its rows drifting. The app passes it. Tests and screenshots do not.
    init(
        recap: YearRecap,
        diskBytes: Int64,
        startingAt index: Int = 0,
        stampLarge: Bool = false,
        wordsLeaving: Double = 0,
        playsIntro: Bool = false,
        onClose: @escaping () -> Void
    ) {
        self.recap = recap
        self.diskBytes = diskBytes
        self.onClose = onClose
        _index = State(initialValue: index)
        _wordsIndex = State(initialValue: index)
        _wordsLeaving = State(initialValue: wordsLeaving)
        self.playsIntro = playsIntro && index == 0
        let waits = playsIntro && index == 0
        _coverArrived = State(initialValue: waits ? 0 : 1)
        _coverPlateShown = State(initialValue: !waits)
        _coverStampShown = State(initialValue: !waits)
        _coverClosed = State(initialValue: !waits)
        _showsStampLarge = State(initialValue: stampLarge)
    }

    private var facts: [YearRecapFact] { recap.facts }
    private var screenCount: Int { Self.screenCount(for: recap) }
    private var isCover: Bool { index == 0 }
    private var isShare: Bool { index == screenCount - 1 }
    /// The thank-you, the screen before the share screen in Purge's first year.
    private var isThanks: Bool { Self.showsThanks(for: recap) && index == screenCount - 2 }

    /// The year Purge came out ends on a note of thanks. Later years do not.
    static func showsThanks(for recap: YearRecap) -> Bool {
        recap.year == YearRecap.firstYear()
    }

    /// The cover, a screen per fact, the thank-you in its year, and the share screen.
    static func screenCount(for recap: YearRecap) -> Int {
        recap.facts.count + 2 + (showsThanks(for: recap) ? 1 : 0)
    }
    private var fact: YearRecapFact? { facts.indices.contains(index - 1) ? facts[index - 1] : nil }
    /// The fact whose words are showing. It follows `factOnPage` once the
    /// last screen's words have left.
    private var wordsFact: YearRecapFact? {
        wordsIndex == 0 ? facts.first : (facts.indices.contains(wordsIndex - 1) ? facts[wordsIndex - 1] : nil)
    }
    private var wordsAreThanks: Bool { Self.showsThanks(for: recap) && wordsIndex == screenCount - 2 }
    /// The fact drawn on the page. Under the cover it is the first one, already
    /// whole, so unzipping the cover uncovers a finished screen and zipping it
    /// shut covers one, with nothing appearing or vanishing underneath.
    private var factOnPage: YearRecapFact? { isCover ? facts.first : fact }

    var body: some View {
        let metrics = AppStyle.Recap.Metrics(width: AppStyle.Recap.sheetWidth)
        ZStack(alignment: .topLeading) {
            page(metrics)
                .blur(radius: showsStampLarge ? metrics.stampBackdropBlur : 0)
                .accessibilityHidden(showsStampLarge)

            if showsStampLarge {
                stampBackdrop(metrics)
            }
            // The stamp sits above the page, so it stays sharp while the page blurs.
            stamp(metrics)
            // Above the stamp, so the stamp never covers a band's name.
            coverTip(metrics)
            closeButton(metrics)
        }
        .frame(width: AppStyle.Recap.sheetWidth, height: metrics.height)
        .clipped()
        .environment(\.colorScheme, .light)
        .contentShape(Rectangle())
        .gesture(pressGesture)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            appIsAway = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appIsAway = false
        }
        .onChange(of: isPaused) { paused in
            if paused { pauseAutoplay() } else { resumeAutoplay() }
        }
        .background { keys }
        .onAppear(perform: playIntro)
        .onDisappear { autoplay?.cancel() }
        .background {
            YearRecapSwipe { step in
                // A swipe turns the page like a click does. Not while the
                // stamp is forward, which holds the page.
                move(by: step)
            }
        }
        .accessibilityAction(.escape, closeOrPutStampBack)
        .accessibilityAction(named: Text("Next")) { move(by: 1) }
        .accessibilityAction(named: Text("Back")) { move(by: -1) }
    }

    /// The page under the stamp: the artwork, the words, the cover, the share
    /// screen and the controls.
    private func page(_ metrics: AppStyle.Recap.Metrics) -> some View {
        ZStack(alignment: .topLeading) {
            AppColors.Recap.paper

            YearRecapFactArtwork(
                recap: recap, fact: factOnPage, lightsAll: isThanks, metrics: metrics,
                playsIn: hasMoved && !reduceMotion,
                isCovered: isCover, buildsWhenUncovered: !reduceMotion
            )
                .opacity((factOnPage == nil && !isThanks) || !coverClosed ? 0 : 1)
                .accessibilityHidden(isCover)

            // The words lag the page by a beat. On a page turn the old ones
            // delete themselves first, the headline from its end as if by
            // backspace, and only then are the new ones put in their place.
            if let fact = wordsFact {
                YearRecapFactColumn(
                    recap: recap, fact: fact, diskBytes: diskBytes, metrics: metrics,
                    playsIn: hasMoved && !reduceMotion,
                    isCovered: isCover, countsWhenUncovered: !reduceMotion,
                    leaving: wordsLeaving
                )
                .id(fact.id)
                .accessibilityHidden(isCover)
                .transition(.identity)
                .opacity(coverClosed ? 1 : 0)
            }

            if wordsAreThanks {
                YearRecapThanksColumn(recap: recap, metrics: metrics, playsIn: hasMoved && !reduceMotion)
                    .opacity(1 - wordsLeaving)
                    .transition(.identity)
            }

            // The cover lies over the first fact. Its rows are opaque, so nothing
            // of that fact shows until they slide apart.
            YearRecapCover(
                recap: recap, metrics: metrics, isOpen: !isCover,
                arrived: coverArrived, showsPlate: coverPlateShown, drifts: playsIntro && !reduceMotion,
                hover: $coverHover, namesBands: coverClosed && coverPlateShown
            )
                .animation(reduceMotion ? nil : .easeOut(duration: AppStyle.Recap.coverPlateArrives), value: coverPlateShown)
                .allowsHitTesting(isCover)
                .accessibilityHidden(!isCover)

            if isShare {
                YearRecapShareScreen(
                    recap: recap, metrics: metrics, playsIn: hasMoved && !reduceMotion, onReplay: replay
                )
                    // It brings itself in. Leaving, it fades.
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }

            progress(metrics)
            controls(metrics)
        }
    }

    private func playIntro() {
        guard playsIntro else { return }
        guard !reduceMotion else {
            coverArrived = 1
            coverPlateShown = true
            coverStampShown = true
            coverClosed = true
            return
        }
        // The recap takes a moment to fade in, and the cover waits for it.
        let start = AppStyle.Recap.overlayFade
        withAnimation(
            .timingCurve(0.5, 0, 0.12, 1, duration: AppStyle.Recap.unzipDuration).delay(start)
        ) { coverArrived = 1 }
        finishCoverArrival(rowsStartAt: start)
    }

    /// What follows the cover's rows coming together, the first time and on
    /// every replay: the page underneath is put in place once they have
    /// closed, the plate arrives as the last of them land, and the stamp is
    /// pressed on, coming down from large and landing with a small bounce.
    private func finishCoverArrival(rowsStartAt start: Double) {
        let rows = AppStyle.Recap.unzipDuration
        recapAfter(start + rows) { coverClosed = true }
        let plateAt = start + rows * 0.85
        // The cover animates the plate's arrival itself.
        Task {
            try? await Task.sleep(for: .seconds(plateAt))
            coverPlateShown = true
        }
        withAnimation(
            .spring(response: AppStyle.Recap.coverStampArrives, dampingFraction: 0.62)
                .delay(plateAt + AppStyle.Recap.coverPlateArrives)
        ) { coverStampShown = true }
    }

    /// A hidden extra on the cover: pointing at a band names it. Near the
    /// trailing or bottom edge the label sits on the other side of the
    /// pointer, so it stays on the page.
    @ViewBuilder
    private func coverTip(_ metrics: AppStyle.Recap.Metrics) -> some View {
        if let hover = coverHover, isCover, !showsStampLarge, !isOverStamp(hover.point, metrics) {
            let x = metrics.outerInset + hover.point.x
            let y = metrics.outerInset + hover.point.y
            let flipsX = x > AppStyle.Recap.sheetWidth * AppStyle.Recap.tipFlipShare
            let flipsY = y > metrics.height * AppStyle.Recap.tipFlipShare
            // The label sits below and after the pointer. Near the trailing or
            // bottom edge it moves to the other side by its own measured size.
            // That move is a separate offset from the one that follows the
            // pointer, so the pointer's quick, constant updates cannot cut
            // the swing short.
            YearRecapCoverTip(recap: recap, band: hover.band, metrics: metrics)
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { coverTipSize = proxy.size }
                            .onChange(of: proxy.size) { coverTipSize = $0 }
                    }
                }
                .offset(
                    x: flipsX ? -(coverTipSize.width + metrics.tipOffsetX * 2) : 0,
                    y: flipsY ? -(coverTipSize.height + metrics.tipOffsetY * 2) : 0
                )
                .animation(
                    reduceMotion ? nil : .spring(response: AppStyle.Recap.tipSwing, dampingFraction: 0.9),
                    value: [flipsX, flipsY]
                )
                .frame(width: 0, height: 0, alignment: .topLeading)
                .offset(x: x + metrics.tipOffsetX, y: y + metrics.tipOffsetY)
            // It glides after the pointer instead of sticking to it.
            .animation(reduceMotion ? nil : .easeOut(duration: AppStyle.Recap.tipGlide), value: hover.point)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The stamp is not a band, so the pointer over it names nothing.
    private func isOverStamp(_ point: CGPoint, _ metrics: AppStyle.Recap.Metrics) -> Bool {
        let radius = metrics.stampSize / 2
        let centre = CGPoint(
            x: AppStyle.Recap.sheetWidth - metrics.coverStampInset - radius - metrics.outerInset,
            y: metrics.height - metrics.coverStampInset - radius - metrics.outerInset
        )
        return hypot(point.x - centre.x, point.y - centre.y) <= radius
    }

    /// Where the light falls on the stamp's own artwork. The pointer is
    /// measured on the page, and the stamp may be turned, so the point is
    /// turned back by the same amount about the stamp's middle.
    private func stampLight(turnedBy degrees: Double) -> UnitPoint {
        guard degrees != 0 else { return stampLightAt }
        let angle = -degrees * .pi / 180
        let x = stampLightAt.x - 0.5
        let y = stampLightAt.y - 0.5
        return UnitPoint(x: 0.5 + x * cos(angle) - y * sin(angle), y: 0.5 + x * sin(angle) + y * cos(angle))
    }

    private func setStampLarge(_ large: Bool) {
        // A smooth glide with no overshoot, on the quick side.
        withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.12, 1, duration: AppStyle.Recap.stampGlideDuration)) {
            showsStampLarge = large
            // It travels flat, and peels afresh for the pointer where it lands.
            stampPeel = 0
        }
        stampPeelArmed = true
    }

    /// Esc and the close button put the stamp back first, then close the recap.
    private func closeOrPutStampBack() {
        if showsStampLarge {
            setStampLarge(false)
        } else {
            onClose()
        }
    }

    /// A veil of paper over the blurred page, behind the stamp while it is forward.
    private func stampBackdrop(_ metrics: AppStyle.Recap.Metrics) -> some View {
        AppColors.Recap.paper.opacity(AppStyle.Recap.Metrics.stampBackdropVeil)
            .frame(width: AppStyle.Recap.sheetWidth, height: metrics.height)
            .transition(.opacity)
            .accessibilityHidden(true)
    }

    private func move(by step: Int) {
        guard !showsStampLarge else { return }
        let target = index + step
        guard (0..<screenCount).contains(target) else { return }
        hasMoved = true
        let fromCover = isCover
        withAnimation(reduceMotion ? nil : .easeInOut(duration: AppStyle.Recap.pageTurnDuration)) {
            index = target
        }
        startAutoplay(fromCover: fromCover)
        // The cover and the first fact share their words, so nothing leaves.
        let sameWords = min(wordsIndex, 1) == min(target, 1) && max(wordsIndex, target) <= 1
        guard !reduceMotion, !sameWords else {
            wordsIndex = target
            wordsLeaving = 0
            return
        }
        withAnimation(.linear(duration: AppStyle.Recap.wordsLeaveDuration)) { wordsLeaving = 1 }
        Task {
            try? await Task.sleep(for: .seconds(AppStyle.Recap.wordsLeaveDuration))
            // A second click during the wait has moved on. The words go
            // straight to wherever the page is now.
            var instantly = Transaction()
            instantly.disablesAnimations = true
            withTransaction(instantly) {
                wordsIndex = index
                wordsLeaving = 0
            }
        }
    }

    /// Back to the cover, which arrives the way it did the first time: its
    /// rows zip shut over a blank page, the plate follows, and the stamp is
    /// pressed on. The stamp does not travel there from where it was.
    private func replay() {
        autoplay?.cancel()
        dwellTotal = 0
        dwellResumed = nil
        pausedByKey = false
        var instantly = Transaction()
        instantly.disablesAnimations = true
        withTransaction(instantly) {
            wordsIndex = 0
            wordsLeaving = 0
            if !reduceMotion {
                // Out of sight until their turn, as when the recap first opens.
                coverStampShown = false
                coverPlateShown = false
                coverClosed = false
            }
        }
        // Leaving the last screen closes the cover: its rows slide together.
        withAnimation(reduceMotion ? nil : .easeInOut(duration: AppStyle.Recap.pageTurnDuration)) {
            index = 0
        }
        if !reduceMotion {
            finishCoverArrival(rowsStartAt: 0)
        }
    }

    /// How long the screen at `screen` takes to play itself in, in seconds.
    /// It follows the same steps the screen does.
    private func playLength(at screen: Int, fromCover: Bool) -> Double {
        let style = AppStyle.Recap.self
        func typing(_ headline: String) -> Double {
            min(style.typingLongest, Double(headline.count) * style.typingPerCharacter)
        }
        if Self.showsThanks(for: recap), screen == screenCount - 2 {
            return style.wordsLeaveDuration + typing(YearRecapCopy.thanksHeadline)
                + 2 * style.thanksStepDelay + style.thanksLineArrives
        }
        guard facts.indices.contains(screen - 1) else { return 0 }
        let fact = facts[screen - 1]
        let text = YearRecapCopy.text(for: fact, in: recap, diskBytes: diskBytes)
        var start = fromCover ? style.unzipDuration * style.coverCountStartShare : style.wordsLeaveDuration
        if let value = text.figure.flatMap({ Double($0.value) }), value == value.rounded() {
            start += YearRecapCountPacing(total: value).duration + style.unitArrives
        }
        let typed = typing(text.plainHeadline)
        var settleAt = start + typed * style.settleAfterTyping
        var end = 0.0
        switch fact {
        case .uninstalledApps(let apps):
            let names = Double(min(apps.count, style.namesShown))
            let strikeAt = start + typed + style.stepPause + names * style.nameArrives + style.stepPause
            settleAt = strikeAt + names * style.nameStruck + style.stepPause / 2
        case .situationship(let offender):
            let counting = min(style.tallyLongest, Double(offender.times) * style.tallySquareArrives)
            settleAt = start + typed + style.stepPause / 2 + counting + style.stepPause / 2
        case .busiestDay(let day):
            end = style.pageTurnDuration + style.dayGraphGrowDuration + style.shinePause
                + YearRecapDayGraph.shineDuration(squares: day.cleansByWeekday.max() ?? 0)
        case .total, .freeloader, .biggestItem:
            break
        }
        return max(end, settleAt + style.settleDuration)
    }

    /// The words a screen brings in last, which are the ones still unread when
    /// its animation ends: the line under a fact's headline, or the two
    /// paragraphs of the thank-you. The headline is read as it types.
    private func lastWords(at screen: Int) -> String {
        if Self.showsThanks(for: recap), screen == screenCount - 2 {
            return YearRecapCopy.thanksStory + " " + YearRecapCopy.thanksClosing
        }
        guard facts.indices.contains(screen - 1) else { return "" }
        return YearRecapCopy.text(for: facts[screen - 1], in: recap, diskBytes: diskBytes).sub
    }

    /// Starts the wait for the screen now showing. The cover waits for a
    /// click and the share screen is the end, so neither turns itself. Nor
    /// does anything with Reduce Motion on: pages that move on their own are
    /// the kind of motion that setting asks to be spared.
    private func startAutoplay(fromCover: Bool) {
        autoplay?.cancel()
        // Turning the page by hand ends a pause made with Space.
        pausedByKey = false
        guard !reduceMotion, !isCover, !isShare else {
            dwellTotal = 0
            dwellResumed = nil
            return
        }
        let total = playLength(at: index, fromCover: fromCover) + YearRecapCopy.readingTime(lastWords(at: index))
        dwellTotal = total
        dwellSpent = 0
        dwellResumed = nil
        // The figures are handed over as they are, not read back from the
        // state just written, which may not answer with them yet.
        if !isHeld, !showsStampLarge, !appIsAway { runAutoplay(total: total, spent: 0) }
    }

    /// The page waits while the user holds it, has paused it with Space, has
    /// the stamp brought forward, or has gone to another app.
    private var isPaused: Bool {
        isHeld || pausedByKey || showsStampLarge || appIsAway
    }

    /// Carries on the wait from where it stopped: the bar fills the rest of
    /// the way in the time that is left, and then the page turns.
    private func resumeAutoplay() {
        guard dwellTotal > 0, dwellResumed == nil else { return }
        runAutoplay(total: dwellTotal, spent: dwellSpent)
    }

    private func runAutoplay(total: Double, spent: Double) {
        autoplay?.cancel()
        let left = max(0, total - spent)
        dwellResumed = Date()
        autoplay = Task {
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled else { return }
            move(by: 1)
        }
    }

    /// Stops the wait where it is. The bar stops with it, which is how the
    /// user sees the page is held.
    private func pauseAutoplay() {
        guard dwellTotal > 0, let resumed = dwellResumed else { return }
        autoplay?.cancel()
        dwellSpent = min(dwellTotal, dwellSpent + Date().timeIntervalSince(resumed))
        dwellResumed = nil
    }

    /// A press on the page. A quick one is a click, which turns the page. One
    /// held longer pauses the page for as long as it is held.
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { _ in
                guard pressed == nil else { return }
                let began = Date()
                pressed = began
                Task {
                    try? await Task.sleep(for: .seconds(AppStyle.Recap.holdToPauseAfter))
                    if pressed == began { isHeld = true }
                }
            }
            .onEnded { value in
                let wasHeld = isHeld
                pressed = nil
                isHeld = false
                guard !wasHeld else { return }
                // With the stamp forward, a click anywhere puts it back.
                if showsStampLarge {
                    setStampLarge(false)
                } else if value.location.x < AppStyle.Recap.sheetWidth * AppStyle.Recap.backZone {
                    move(by: -1)
                } else {
                    move(by: 1)
                }
            }
    }

    /// The stamp sits on the artwork's corner: bottom trailing on the cover, top
    /// trailing of the block on a fact, and it travels between the two. The
    /// share card carries its own.
    ///
    /// A click brings the stamp itself forward: it glides to the middle, grows,
    /// and turns until its lettering is level, since the artwork is drawn tilted.
    private func stamp(_ metrics: AppStyle.Recap.Metrics) -> some View {
        let large = showsStampLarge
        let size = large ? metrics.stampLargeSize : metrics.stampSize
        let restX = isCover ? AppStyle.Recap.sheetWidth - metrics.coverStampInset - metrics.stampSize : metrics.stampLeading
        let restY = isCover ? metrics.height - metrics.coverStampInset - metrics.stampSize : metrics.stampTop
        let x = large ? (AppStyle.Recap.sheetWidth - size) / 2 : restX
        let y = large ? (metrics.height - size) / 2 : restY
        return YearRecapStamp(
            size: size,
            shadowRadius: large ? metrics.stampLargeShadowRadius : metrics.stampShadowRadius,
            shadowOffset: large ? metrics.stampLargeShadowOffset : metrics.stampShadowOffset,
            peel: stampPeel,
            // Brought forward, the stamp is turned to set its lettering
            // level. The pointer's direction is measured on the page, so the
            // same turn is taken off it to find the edge on the stamp itself.
            angle: stampPeelAngle - (large ? AppStyle.Recap.stampLevelAngle * .pi / 180 : 0),
            gloss: stampGloss,
            light: stampLight(turnedBy: large ? AppStyle.Recap.stampLevelAngle : 0)
        )
            .rotationEffect(.degrees(large ? AppStyle.Recap.stampLevelAngle : 0))
            .contentShape(Circle())
            // A click on it does not turn the page.
            .onTapGesture { setStampLarge(!large) }
            // Pointing at it lifts the edge nearest the pointer, like a sticker's.
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    let offset = CGPoint(x: point.x - size / 2, y: point.y - size / 2)
                    // How far in from the edge the pointer is: 0 on the edge, 1 at the middle.
                    let inward = max(0, 1 - hypot(offset.x, offset.y) / (size / 2))
                    // Light falls where the pointer is, at once, peel or no peel.
                    stampLightAt = UnitPoint(x: point.x / size, y: point.y / size)
                    if stampGloss < 1 {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: AppStyle.Recap.stampGlossFades)) { stampGloss = 1 }
                    }
                    // The peel is for a pointer arriving. Once the pointer has
                    // gone far enough in for the stamp to lie flat, it stays
                    // flat, whichever way the pointer goes, until the pointer
                    // has left the stamp and come back.
                    guard stampPeelArmed else { break }
                    if inward >= AppStyle.Recap.stampPeelFlatBy {
                        stampPeelArmed = false
                    }
                    // Near the middle no edge is nearest, so the lifted one
                    // stays where it is.
                    var angle = stampPeelAngle
                    if inward < 1 - AppStyle.Recap.stampPeelDeadZone {
                        angle = YearRecapStampFold.angle(toward: offset, from: stampPeelAngle)
                    }
                    // A small change of edge keeps up with the pointer. A big
                    // one takes longer, so the peel is seen to travel round
                    // the rim.
                    let turn = min(1, abs(angle - stampPeelAngle) / .pi)
                    let duration = AppStyle.Recap.stampPeelFollow + turn * AppStyle.Recap.stampPeelSwing
                    withAnimation(reduceMotion ? nil : .easeOut(duration: duration)) {
                        stampPeelAngle = angle
                        stampPeel = stampPeelArmed ? YearRecapStampFold.peel(pointerInward: inward) : 0
                    }
                case .ended:
                    // Outside again: the next arrival peels.
                    stampPeelArmed = true
                    withAnimation(reduceMotion ? nil : .easeOut(duration: AppStyle.Recap.stampGlossFades)) { stampGloss = 0 }
                    withAnimation(reduceMotion ? nil : .spring(response: AppStyle.Recap.stampPeelSpring, dampingFraction: 0.8)) {
                        stampPeel = 0
                    }
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(String(localized: "Shows the stamp larger"))
            // Pressed on about its own middle, before it is put in its corner.
            .scaleEffect(coverStampShown ? 1 : AppStyle.Recap.coverStampPressedFrom, anchor: .center)
            .offset(x: x, y: y)
            .opacity(isShare || !coverStampShown ? 0 : 1)
            .allowsHitTesting(!isShare)
            // Between the cover and the first fact it glides from one corner to
            // the other, in step with the rows sliding apart.
            .animation(
                reduceMotion ? nil : .timingCurve(0.5, 0, 0.12, 1, duration: AppStyle.Recap.unzipDuration),
                value: isCover
            )
    }

    /// How far through its wait the screen showing is, 0 to 1, at `date`. It is
    /// read off the clock, so a pause or a skipped page needs no animation to
    /// be stopped or thrown away: the next frame simply draws what is true.
    private func dwelt(at date: Date) -> Double {
        guard dwellTotal > 0 else { return 1 }
        let running = dwellResumed.map { date.timeIntervalSince($0) } ?? 0
        return min(1, max(0, (dwellSpent + running) / dwellTotal))
    }

    /// Back, pause and forward, at the end of the footer line of every screen
    /// between the cover and the share screen. They show that the recap can be
    /// moved through and held, and each one's tooltip names its key.
    @ViewBuilder
    private func controls(_ metrics: AppStyle.Recap.Metrics) -> some View {
        if !isCover, !isShare {
            HStack(spacing: metrics.controlGap) {
                control("chevron.left", String(localized: "Back"), key: "←", metrics) { move(by: -1) }
                control(
                    pausedByKey ? "play.fill" : "pause.fill",
                    pausedByKey ? String(localized: "Play") : String(localized: "Pause"),
                    key: String(localized: "Space"), metrics
                ) { pausedByKey.toggle() }
                control("chevron.right", String(localized: "Next"), key: "→", metrics) { move(by: 1) }
            }
            // Level with the brand in the footer, at the far end of its line.
            .padding(.trailing, AppStyle.Recap.sheetWidth - metrics.textLeading - metrics.textWidth)
            .padding(.bottom, metrics.outerInset - (metrics.closeSize - metrics.footerIcon) / 2)
            .frame(width: AppStyle.Recap.sheetWidth, height: metrics.height, alignment: .bottomTrailing)
            .transition(.opacity)
        }
    }

    private func control(
        _ symbol: String, _ name: String, key: String, _ metrics: AppStyle.Recap.Metrics,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            YearRecapRoundGlyph(symbol: symbol, metrics: metrics)
        }
        .buttonStyle(.plain)
        .help("\(name) (\(key))")
        .accessibilityLabel(name)
    }

    private func progress(_ metrics: AppStyle.Recap.Metrics) -> some View {
        // The clock only runs while a wait is running.
        TimelineView(.animation(minimumInterval: nil, paused: dwellResumed == nil)) { timeline in
            HStack(spacing: metrics.progressGap) {
                ForEach(0..<screenCount, id: \.self) { screen in
                    // A screen that has been passed is full, one still ahead is
                    // empty, and the one showing fills as its time runs.
                    let filled: Double = screen < index ? 1 : (screen == index ? dwelt(at: timeline.date) : 0)
                    Rectangle()
                        .fill(AppColors.Recap.hairline)
                        .overlay(alignment: .leading) {
                            GeometryReader { proxy in
                                Rectangle()
                                    .fill(AppColors.Recap.ink)
                                    .frame(width: proxy.size.width * filled)
                            }
                        }
                        .frame(height: metrics.progressHeight)
                }
            }
            // Nothing here is animated by a page turn. The fill is the clock's.
            .transaction { $0.animation = nil }
        }
        .padding(.leading, metrics.outerInset)
        .padding(.trailing, metrics.progressTrailing)
        .padding(.top, metrics.progressTop)
        .frame(width: AppStyle.Recap.sheetWidth, alignment: .top)
        // The cover has no bar. It comes in with the first screen.
        .opacity(isCover ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Screen \(index + 1) of \(screenCount)"))
    }

    /// A small round button at the end of the progress bar. Esc presses it.
    private func closeButton(_ metrics: AppStyle.Recap.Metrics) -> some View {
        Button(action: closeOrPutStampBack) {
            YearRecapRoundGlyph(symbol: "xmark", metrics: metrics)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .help("Close")
        .accessibilityLabel("Close")
        .padding(.top, metrics.closeTop)
        .padding(.trailing, metrics.closeTrailing)
        .frame(width: AppStyle.Recap.sheetWidth, alignment: .topTrailing)
    }

    /// The arrow keys and Space. Buttons that draw nothing, because
    /// a view takes key presses this way on macOS 13.
    private var keys: some View {
        ZStack {
            Button(action: { move(by: 1) }) { EmptyView() }
                .keyboardShortcut(.rightArrow, modifiers: [])
            // Space pauses and carries on. On the cover, which waits anyway,
            // it opens the recap.
            Button(action: { if isCover { move(by: 1) } else { pausedByKey.toggle() } }) { EmptyView() }
                .keyboardShortcut(.space, modifiers: [])
            Button(action: { move(by: -1) }) { EmptyView() }
                .keyboardShortcut(.leftArrow, modifiers: [])
        }
        .buttonStyle(.plain)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// Makes a change after `seconds`, all at once. A zero-length animation with a
/// delay is applied straight away, so it cannot be used to wait.
private func recapAfter(_ seconds: Double, _ change: @escaping () -> Void) {
    guard seconds > 0 else { return change() }
    Task {
        try? await Task.sleep(for: .seconds(seconds))
        var instantly = Transaction()
        instantly.disablesAnimations = true
        withTransaction(instantly, change)
    }
}

/// Starts an animated change after `seconds`.
///
/// Each step of a screen playing in is started this way, on its own turn of
/// the run loop. Several animations with different delays begun in the same
/// turn do not keep their own delays: the later steps arrive with the first.
func recapAnimated(after seconds: Double, _ animation: Animation, _ change: @escaping () -> Void) {
    guard seconds > 0 else { return withAnimation(animation, change) }
    Task {
        try? await Task.sleep(for: .seconds(seconds))
        withAnimation(animation, change)
    }
}

// MARK: - Round buttons

/// The face of the recap's round buttons: close, back, pause and forward. All
/// four are one size, with a soft grey glyph, on Liquid Glass where the system
/// has it and on a pale disc where it does not.
private struct YearRecapRoundGlyph: View {
    let symbol: String
    let metrics: AppStyle.Recap.Metrics

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: metrics.roundGlyph, weight: .semibold))
            .foregroundStyle(AppColors.Recap.secondary)
            .frame(width: metrics.closeSize, height: metrics.closeSize)
            .modifier(YearRecapGlassDisc())
            .contentShape(Circle())
    }
}

private struct YearRecapGlassDisc: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.background(AppColors.Recap.panel, in: Circle())
        }
    }
}

/// "Unzip", on a dark pill, with an arrow that nudges forward every second or
/// so. A line of text there was easy to read past. A button says where to click.
private struct YearRecapUnzipPill: View {
    let metrics: AppStyle.Recap.Metrics
    /// The arrow moves. Off once the cover has opened, and with Reduce Motion.
    let nudges: Bool

    /// How far forward the arrow is at `date`, 0 to 1: out, back, and then a rest.
    private func nudge(at date: Date) -> Double {
        let cycle = AppStyle.Recap.nudgeEvery
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle
        let out = AppStyle.Recap.nudgeOutShare
        let back = AppStyle.Recap.nudgeBackShare
        func eased(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        if phase < out { return eased(phase / out) }
        if phase < out + back { return 1 - eased((phase - out) / back) }
        return 0
    }

    var body: some View {
        HStack(spacing: metrics.pillGap) {
            Text("Unzip")
                .font(metrics.coverHint)
            TimelineView(.animation(minimumInterval: nil, paused: !nudges)) { timeline in
                Image(systemName: "arrow.right")
                    .font(.system(size: metrics.coverHint.size, weight: .bold))
                    .offset(x: nudges ? metrics.pillNudge * nudge(at: timeline.date) : 0)
            }
        }
        .foregroundStyle(AppColors.Recap.paper)
        .padding(.horizontal, metrics.pillPaddingHorizontal)
        .frame(height: metrics.pillHeight)
        .background(AppColors.Recap.ink, in: Capsule(style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: - Clicks outside

/// Turns a two-finger swipe on the trackpad into a page turn, one page a
/// swipe: fingers moving left go on, and fingers moving right go back.
private struct YearRecapSwipe: NSViewRepresentable {
    let onSwipe: (Int) -> Void

    func makeNSView(context: Context) -> Watcher { Watcher() }

    func updateNSView(_ view: Watcher, context: Context) {
        view.onSwipe = onSwipe
    }

    final class Watcher: NSView {
        var onSwipe: ((Int) -> Void)?
        private var monitor: Any?
        /// How far the fingers have gone in this swipe, and whether it has
        /// already turned a page.
        private var swiped: CGFloat = 0
        private var swipeSpent = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // A trackpad swipe has phases. A mouse wheel has none and is
                // left alone, so a nudge of the wheel never turns a page.
                guard let self, event.window === self.window, !event.phase.isEmpty else { return event }
                if event.phase.contains(.began) {
                    self.swiped = 0
                    self.swipeSpent = false
                }
                // Sideways only: a mostly vertical scroll is not a page turn.
                guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return event }
                // The sign follows the scroll-direction setting. Counted the
                // way the fingers moved, the same swipe turns the same way
                // whichever the user has chosen.
                self.swiped += event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
                if !self.swipeSpent, abs(self.swiped) >= AppStyle.Recap.swipeDistance {
                    self.swipeSpent = true
                    self.onSwipe?(self.swiped < 0 ? 1 : -1)
                }
                // The recap takes the swipe. The window behind does not scroll.
                return nil
            }
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// The recap laid over the app's window: a dimmed backdrop, and the recap in
/// the middle of it. It fades in and out. A click on the backdrop closes it,
/// as Esc and the close button do.
struct YearRecapOverlay: View {
    let recap: YearRecap
    let diskBytes: Int64
    let onClose: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
        ZStack {
            AppColors.scrim
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .accessibilityHidden(true)
            YearRecapView(recap: recap, diskBytes: diskBytes, playsIntro: true, onClose: onClose)
                .clipShape(shape)
                .shadow(
                    color: AppColors.Recap.overlayShadow,
                    radius: AppStyle.Recap.overlayShadowRadius, x: 0, y: AppStyle.Recap.overlayShadowOffset
                )
                .accessibilityAddTraits(.isModal)
        }
        .ignoresSafeArea()
    }
}

/// The label that names the band under the pointer on the cover. Moving to
/// another band, the old name is deleted from its end and the new one typed
/// in, the colour chip blends across, and the size counts to its new figure.
///
/// Everything shown is worked out from the clock, and a change of band starts
/// from whatever is on screen at that moment. So a fast sweep across several
/// bands never queues up or jumps: each new band just redirects the label.
struct YearRecapCoverTip: View {
    let recap: YearRecap
    let band: YearRecap.Band
    let metrics: AppStyle.Recap.Metrics

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fromName: String
    @State private var toName: String
    @State private var fromBytes: Double
    @State private var toBytes: Double
    @State private var changed = Date.distantPast

    init(recap: YearRecap, band: YearRecap.Band, metrics: AppStyle.Recap.Metrics) {
        self.recap = recap
        self.band = band
        self.metrics = metrics
        let name = YearRecapCopy.bandName(band)
        _fromName = State(initialValue: name)
        _toName = State(initialValue: name)
        _fromBytes = State(initialValue: Double(band.bytes))
        _toBytes = State(initialValue: Double(band.bytes))
    }

    /// The name as it stands `progress` of the way from one to the other: the
    /// old one loses letters from its end down to what the two share, then the
    /// new one gains its own.
    static func retyped(from old: String, to new: String, progress: Double) -> String {
        if progress >= 1 { return new }
        let shared = zip(old, new).prefix { $0 == $1 }.count
        let deleting = old.count - shared
        let typing = new.count - shared
        let step = max(0, progress) * Double(deleting + typing)
        if step < Double(deleting) {
            return String(old.prefix(old.count - Int(step)))
        }
        return String(new.prefix(shared + Int(step - Double(deleting))))
    }

    private func name(at date: Date) -> String {
        let progress = date.timeIntervalSince(changed) / AppStyle.Recap.tipRetypeDuration
        return Self.retyped(from: fromName, to: toName, progress: progress)
    }

    private func bytes(at date: Date) -> Double {
        let progress = min(1, max(0, date.timeIntervalSince(changed) / AppStyle.Recap.tipCountDuration))
        let eased = 1 - pow(1 - progress, 3)
        return fromBytes + (toBytes - fromBytes) * eased
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            HStack(spacing: metrics.tipGap) {
                Rectangle()
                    .fill(recap.bandColor(band).fill)
                    .frame(width: metrics.tipSwatch, height: metrics.tipSwatch)
                    .animation(reduceMotion ? nil : .easeOut(duration: AppStyle.Recap.tipColorBlends), value: band.id)
                (Text(verbatim: "\(name(at: timeline.date))  ").font(metrics.tip)
                    + Text(verbatim: YearRecapCopy.size(Int64(bytes(at: timeline.date).rounded()))).font(metrics.tip.numbers))
                    .foregroundStyle(AppColors.Recap.paper)
                    .lineLimit(1)
            }
            .padding(.vertical, metrics.tipPaddingVertical)
            .padding(.horizontal, metrics.tipPaddingHorizontal)
            .background(AppColors.Recap.ink)
            .fixedSize()
        }
        .onChange(of: band.id) { _ in
            let now = Date()
            // Start from what is showing, mid-change or not.
            fromName = reduceMotion ? YearRecapCopy.bandName(band) : name(at: now)
            fromBytes = reduceMotion ? Double(band.bytes) : bytes(at: now)
            toName = YearRecapCopy.bandName(band)
            toBytes = Double(band.bytes)
            changed = now
        }
    }
}

// MARK: - Cover

/// The band under the pointer on the cover, and where the pointer is, in the
/// pattern's own space.
struct YearRecapCoverHover: Equatable {
    let band: YearRecap.Band
    let point: CGPoint
}

private struct YearRecapCover: View {
    let recap: YearRecap
    let metrics: AppStyle.Recap.Metrics
    /// The cover unzipped: its rows have slid apart and its plate has gone.
    let isOpen: Bool
    /// Opening the recap, the cover zips itself shut: how far its rows have
    /// come together, 0 to 1, and whether the plate has arrived.
    var arrived: Double = 1
    var showsPlate = true
    /// The rows drift sideways while the cover waits.
    var drifts = false

    /// When the drift began. The rows' places are worked out from the clock.
    @State private var driftStart = Date()
    /// Where the pointer was first seen once the cover could name its bands,
    /// and whether it has moved from there since. The label waits for that:
    /// the cover often arrives under a pointer that is standing still.
    @State private var pointerRestedAt: CGPoint?
    @State private var pointerHasMoved = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The band under the pointer, and where the pointer is.
    /// The page draws the label, above the stamp, so the cover only reports it.
    @Binding var hover: YearRecapCoverHover?
    /// False while the cover is still zipping shut, when there is nothing to name.
    var namesBands = true

    private var pattern: YearRecapPattern { YearRecapPattern(seed: recap.patternSeed) }

    var body: some View {
        ZStack {
            patternArea
            plate
        }
        .frame(width: AppStyle.Recap.sheetWidth, height: metrics.height)
        // Each time the cover arrives, on first open, on coming back to it and
        // on a replay, the pointer has to move again before anything is named.
        .onChange(of: namesBands) { _ in forgetPointer() }
        .onChange(of: isOpen) { _ in forgetPointer() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(coverLabel)
        .accessibilityHint(String(localized: "Click to unzip"))
    }

    private var patternArea: some View {
        GeometryReader { proxy in
            // The clock stops once the cover is open, and the rows are out of sight.
            TimelineView(.animation(minimumInterval: nil, paused: !drifts || isOpen)) { timeline in
                YearRecapPatternView(
                    recap: recap, pattern: pattern, open: isOpen ? 1 : 1 - arrived,
                    drift: drifts ? timeline.date.timeIntervalSince(driftStart) : 0
                )
                .animation(
                    reduceMotion ? nil : .timingCurve(0.5, 0, 0.12, 1, duration: AppStyle.Recap.unzipDuration),
                    value: isOpen
                )
            }
                // A hidden extra: pointing at a band names what it is.
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let point):
                        // A pointer that is only resting where the cover came
                        // in names nothing. It has to move first.
                        if namesBands, !pointerHasMoved {
                            if let rested = pointerRestedAt {
                                pointerHasMoved = hypot(point.x - rested.x, point.y - rested.y) > AppStyle.Recap.tipWakesAfter
                            } else {
                                pointerRestedAt = point
                            }
                        }
                        hover = namesBands && pointerHasMoved
                            ? band(at: point, in: proxy.size).map { YearRecapCoverHover(band: $0, point: point) }
                            : nil
                    case .ended:
                        hover = nil
                    }
                }
        }
        .padding(metrics.outerInset)
    }

    private func forgetPointer() {
        pointerRestedAt = nil
        pointerHasMoved = false
        hover = nil
    }

    private func band(at point: CGPoint, in size: CGSize) -> YearRecap.Band? {
        guard size.width > 0, size.height > 0 else { return nil }
        var top = 0.0
        let y = point.y / size.height
        let seconds = drifts ? Date().timeIntervalSince(driftStart) : 0
        for (rowIndex, row) in pattern.rows.enumerated() {
            if y < top + row.height || row == pattern.rows.last {
                // Where the row is now, drift and all.
                let drifted = row.shift + YearRecapPatternView.driftShift(row: rowIndex, seconds: seconds)
                let shift = drifted - drifted.rounded(.down)
                let index = YearRecapPattern.bandIndex(atX: point.x / size.width, shift: shift, bands: recap.bands)
                return index.map { recap.bands[$0] }
            }
            top += row.height
        }
        return nil
    }

    private var plate: some View {
        plateContent
            .opacity(isOpen || !showsPlate ? 0 : 1)
            .scaleEffect(isOpen || !showsPlate ? 0.94 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: AppStyle.Recap.plateFadeDuration), value: isOpen)
    }

    private var plateContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: metrics.plateBrandGap) {
                YearRecapAppIcon(size: metrics.plateBrandIcon)
                Text(verbatim: YearRecapCopy.brand)
                    .font(metrics.coverBrand)
                    .foregroundStyle(AppColors.Recap.ink)
            }
            .padding(.bottom, metrics.plateBrandBelow)

            Text(YearRecapCopy.tagline)
                .font(metrics.coverTagline)
                .foregroundStyle(AppColors.Recap.secondary)
                .padding(.bottom, metrics.plateTaglineBelow)

            Text(verbatim: YearRecapCopy.title(year: recap.year))
                .font(metrics.coverTitle)
                .foregroundStyle(AppColors.Recap.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, metrics.coverTitleTrimTop)
                .padding(.bottom, metrics.coverTitleTrimBottom)

            // The one button on the cover. It is a picture of a button: a click
            // anywhere on the cover opens it, this included.
            YearRecapUnzipPill(metrics: metrics, nudges: !isOpen && !reduceMotion)
                .padding(.top, metrics.plateHintAbove)
        }
        .padding(.horizontal, metrics.platePaddingHorizontal)
        .padding(.top, metrics.platePaddingTop)
        .padding(.bottom, metrics.platePaddingBottom)
        .background(AppColors.Recap.paper)
        // The plate hides the bands under it, so the pointer names nothing there.
        .onHover { inside in
            if inside { hover = nil }
        }
    }

    /// The bands as a sentence, since the pointer's label is out of reach of
    /// VoiceOver and the keyboard.
    private var coverLabel: String {
        let bands = recap.bands
            .map { "\(YearRecapCopy.bandName($0)) \(YearRecapCopy.size($0.bytes))" }
            .formatted(.list(type: .and))
        return "\(YearRecapCopy.title(year: recap.year)). \(YearRecapCopy.tagline). \(bands)"
    }
}

// MARK: - Facts

/// How the year's total counts up as the cover opens: an even pace for most of
/// the way, a short braking stretch, and then the last few numbers one at a
/// time, each waiting longer than the one before. For 725 that is a run to
/// 360, a gradual slowdown to 720, then 721, 722, 723, 724, 725.
nonisolated struct YearRecapCountPacing {
    let total: Double
    /// Numbers counted one at a time at the end, and the stretch before them
    /// that slows down. Both shrink for a small total.
    private let trickled: Double
    private let braked: Double
    private let steadyTime: Double
    private let brakeTime: Double
    /// How long each of the last numbers waits before the next.
    private let beats: [Double]
    /// Numbers a second on the even stretch, and how fast that pace decays.
    private let pace: Double
    private let decay: Double

    init(total: Double) {
        self.total = max(0, total)
        let allBeats = AppStyle.Recap.coverCountBeats
        trickled = min(Double(allBeats.count), (self.total / 4).rounded(.down))
        // A small total keeps the longest waits, the ones nearest the end.
        beats = Array(allBeats.suffix(Int(trickled)))
        braked = min(Double(AppStyle.Recap.coverCountBraked), ((self.total - trickled) / 2).rounded(.down))
        let steadyEnd = self.total - trickled - braked
        // A small total would crawl if its even stretch took as long as a
        // large one's, so it runs at least at the slowest even pace.
        steadyTime = min(AppStyle.Recap.coverCountSteadyDuration, steadyEnd / AppStyle.Recap.coverCountSlowestPace)
        pace = steadyTime > 0 ? steadyEnd / steadyTime : 0
        // The pace falls away to the first of those waits, which is where the
        // one-at-a-time numbers pick up, so nothing jolts.
        let slow = beats.first.map { 1 / $0 } ?? pace
        if braked > 0, pace > slow {
            decay = (pace - slow) / braked
            brakeTime = log(pace / slow) / decay
        } else {
            decay = 0
            brakeTime = pace > 0 ? braked / pace : 0
        }
    }

    var duration: Double { steadyTime + brakeTime + beats.reduce(0, +) }

    /// When the count reaches `value`, in seconds. The count never goes back,
    /// so halving finds it.
    func time(reaching value: Double) -> Double {
        if value <= 0 { return 0 }
        if value >= total { return duration }
        var low = 0.0
        var high = duration
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if self.value(at: middle) < value { low = middle } else { high = middle }
        }
        return high
    }

    /// The number showing `time` seconds into the count.
    func value(at time: Double) -> Double {
        if time <= 0 { return 0 }
        if time >= duration { return total }
        let steadyEnd = total - trickled - braked
        if time < steadyTime { return pace * time }
        let braking = time - steadyTime
        if braking < brakeTime {
            return decay > 0
                ? steadyEnd + pace / decay * (1 - exp(-decay * braking))
                : steadyEnd + pace * braking
        }
        var waited = braking - brakeTime
        var passed = 0.0
        for beat in beats {
            guard waited >= beat else { break }
            waited -= beat
            passed += 1
        }
        return total - trickled + passed
    }
}

/// The block beside a fact: the mosaic with that fact's band lit, or the day
/// graph. It stays in place from fact to fact and only its contents change.
private struct YearRecapFactArtwork: View {
    let recap: YearRecap
    let fact: YearRecapFact?
    /// The thank-you has no fact of its own and shows the whole year lit.
    let lightsAll: Bool
    let metrics: AppStyle.Recap.Metrics
    /// `true` lets the day graph fill itself in when it arrives.
    let playsIn: Bool
    /// The cover lies over the mosaic. As it opens, the blocks arrive in step
    /// with the total counting up beside them.
    private let isCovered: Bool
    private let buildsWhenUncovered: Bool
    @State private var built: Double
    /// Counts the cover's openings and closings, so a late reset can tell
    /// whether it is still wanted.
    @State private var turns = 0

    init(
        recap: YearRecap, fact: YearRecapFact?, lightsAll: Bool = false, metrics: AppStyle.Recap.Metrics,
        playsIn: Bool, isCovered: Bool = false, buildsWhenUncovered: Bool = false
    ) {
        self.recap = recap
        self.fact = fact
        self.lightsAll = lightsAll
        self.metrics = metrics
        self.playsIn = playsIn
        self.isCovered = isCovered
        self.buildsWhenUncovered = buildsWhenUncovered
        _built = State(initialValue: isCovered && buildsWhenUncovered ? 0 : 1)
    }

    /// When each block fills, in step with the total counting beside it. A
    /// total that does not count, such as "1.4 TB", fills at the pace of 100.
    private var schedule: YearRecapFillSchedule {
        let value = Double(YearRecapCopy.figure(recap.headlineBytes).value)
        let counts = value.map { $0 == $0.rounded() } ?? false
        return YearRecapFillSchedule(recap: recap, pacing: YearRecapCountPacing(total: counts ? value ?? 100 : 100))
    }

    var body: some View {
        ZStack {
            YearRecapBuildingMosaic(
                recap: recap, litBandIDs: litBandIDs, carved: fact?.carvedOffender(in: recap),
                progress: built, schedule: schedule, metrics: metrics
            )
                .opacity(dayToShow == nil ? 1 : 0)
            if let dayToShow {
                YearRecapPlayedDayGraph(day: dayToShow, metrics: metrics, playsIn: playsIn)
                    .transition(.opacity)
            }
        }
        .frame(width: metrics.artworkWidth, height: metrics.height - metrics.artworkTop - metrics.outerInset)
        .offset(x: metrics.outerInset, y: metrics.artworkTop)
        .allowsHitTesting(false)
        .onChange(of: isCovered) { covered in
            guard buildsWhenUncovered else { return }
            turns += 1
            if covered {
                // Emptied once the cover has closed over it, unless it has
                // been opened again in the meantime.
                let turn = turns
                recapAfter(AppStyle.Recap.unzipDuration) {
                    if turns == turn { built = 0 }
                }
            } else {
                let duration = schedule.duration
                let start = AppStyle.Recap.unzipDuration * AppStyle.Recap.coverCountStartShare
                withAnimation(.linear(duration: duration).delay(start)) { built = 1 }
            }
        }
    }

    /// No fact lights nothing. A fact that lights every band answers `nil`.
    private var litBandIDs: [String]? {
        if lightsAll { return nil }
        guard let fact else { return [] }
        return fact.litBandIDs(in: recap)
    }

    private var dayToShow: YearRecap.BusiestDay? {
        if case .busiestDay(let day) = fact { return day }
        return nil
    }
}

/// The words beside the artwork, set from the bottom up: figure, headline,
/// anything the fact adds, the line under it, and the footer.
private struct YearRecapFactColumn: View, Animatable {
    let recap: YearRecap
    let fact: YearRecapFact
    let diskBytes: Int64
    let metrics: AppStyle.Recap.Metrics

    /// How far the figure has counted, the headline has typed, and the rest
    /// has arrived, each 0 to 1.
    @State private var counted: Double
    @State private var typed: Double
    @State private var settled: Double
    /// The count paces itself: steady, then slowing, then its last numbers
    /// one at a time. Otherwise the pace is the animation's own curve.
    @State private var countTrickles = false
    /// The unit beside the figure, 0 to 1. Under the cover it is held back
    /// until the count has landed on the total.
    @State private var unitShown: Double
    /// The figure waits out of sight while the last screen's words leave.
    @State private var figureShown: Double
    /// The app's icon, 0 to 1. It has its own spring, so it arrives the same
    /// way on every screen, whatever the words beside it are doing.
    @State private var iconShown: Double
    /// Counts the cover's openings and closings, so a late reset can tell
    /// whether it is still wanted.
    @State private var turns = 0
    /// How far the words are into leaving, 0 to 1. The headline untypes, the
    /// figure runs down and the rest fades. It animates, so the screen is
    /// redrawn at every step of the way.
    var leaving: Double

    var animatableData: Double {
        get { leaving }
        set { leaving = newValue }
    }
    /// On the apps screen: the names arriving, then being struck out. The
    /// situationship's tally counts itself out with the first of the two.
    @State private var namesShown: Double
    @State private var namesStruck: Double
    private let playsIn: Bool
    /// The cover lies over this screen. Underneath, its figure waits at zero
    /// with no words. As the cover opens the figure counts up, then the
    /// headline types in and the line under it arrives.
    private let isCovered: Bool
    private let countsWhenUncovered: Bool

    private var extrasPlayThemselves: Bool {
        switch fact {
        case .uninstalledApps, .situationship: true
        case .total, .freeloader, .biggestItem, .busiestDay: false
        }
    }

    /// - Parameter playsIn: `true` counts the figure up, types the headline and
    ///   then brings in the rest. `false` shows the screen whole.
    init(
        recap: YearRecap, fact: YearRecapFact, diskBytes: Int64, metrics: AppStyle.Recap.Metrics,
        playsIn: Bool, isCovered: Bool = false, countsWhenUncovered: Bool = false, leaving: Double = 0
    ) {
        self.leaving = leaving
        self.isCovered = isCovered
        self.countsWhenUncovered = countsWhenUncovered
        self.recap = recap
        self.fact = fact
        self.diskBytes = diskBytes
        self.metrics = metrics
        self.playsIn = playsIn
        let start: Double = playsIn ? 0 : 1
        let first: Double = isCovered && countsWhenUncovered ? 0 : start
        _counted = State(initialValue: first)
        // A figure that is about to count up starts without its unit.
        let counts = Self.wholeFigure(YearRecapCopy.text(for: fact, in: recap, diskBytes: diskBytes)) != nil
        _unitShown = State(initialValue: (isCovered && countsWhenUncovered) || (playsIn && counts) ? 0 : 1)
        _figureShown = State(initialValue: playsIn ? 0 : 1)
        _iconShown = State(initialValue: playsIn ? 0 : 1)
        _typed = State(initialValue: first)
        _settled = State(initialValue: first)
        _namesShown = State(initialValue: start)
        _namesStruck = State(initialValue: start)
    }

    /// The icon of the app this screen is about, when Purge can find that app
    /// on this Mac. The screens about one named thing have one. Without an
    /// icon the screen is as it always was, with nothing in the icon's place.
    private var appIcon: NSImage? {
        switch fact {
        case .freeloader(let offender), .situationship(let offender):
            BrandIconService.shared.recapAppIcon(name: offender.name, path: offender.path)
        case .biggestItem(let item):
            BrandIconService.shared.recapAppIcon(name: item.name, path: item.path)
        case .total, .uninstalledApps, .busiestDay:
            nil
        }
    }

    /// A figure that counts up: a whole number. One with a fraction, such as
    /// "1.4" for terabytes, is shown as it is.
    private static func wholeFigure(_ text: YearRecapFactText) -> Double? {
        guard let value = text.figure.flatMap({ Double($0.value) }), value == value.rounded() else { return nil }
        return value
    }

    /// Counts the figure up from `start` seconds on, at its own pace, and
    /// brings in the unit when it lands. Answers when the words may begin.
    private func playFigure(_ text: YearRecapFactText, from start: Double, turn: Int) -> Double {
        recapAfter(start) { figureShown = 1 }
        guard let whole = Self.wholeFigure(text) else {
            counted = 1
            unitShown = 1
            return start
        }
        let counting = YearRecapCountPacing(total: whole).duration
        // A steady pace, then slowing from about midway. The last few
        // numbers tick over one at a time.
        countTrickles = true
        step(start, .linear(duration: counting), turn: turn) { counted = 1 }
        let unitAt = start + counting
        step(unitAt, .easeOut(duration: AppStyle.Recap.unitArrives), turn: turn) { unitShown = 1 }
        return unitAt + AppStyle.Recap.unitArrives
    }

    /// One step of the screen playing in, begun `delay` seconds from now. A
    /// step is dropped if the cover has opened or closed since it was set.
    private func step(_ delay: Double, _ animation: Animation, turn: Int, _ change: @escaping () -> Void) {
        recapAnimated(after: delay, animation) {
            guard turns == turn else { return }
            change()
        }
    }

    private func playIn(_ text: YearRecapFactText) {
        // Under the cover it waits. Opening the cover is what plays it.
        guard playsIn, !isCovered else { return }
        let typing = min(
            AppStyle.Recap.typingLongest,
            Double(text.plainHeadline.count) * AppStyle.Recap.typingPerCharacter
        )
        // The icon leads, with a spring of its own.
        withAnimation(.spring(response: AppStyle.Recap.factIconSpring, dampingFraction: AppStyle.Recap.factIconBounce)) {
            iconShown = 1
        }
        // The old words fade out first, then the new ones begin. A figure
        // counts up before its headline types.
        let turn = turns
        let wait = playFigure(text, from: 0, turn: turn)
        step(wait, .linear(duration: typing), turn: turn) { typed = 1 }

        // The apps screen goes in steps: the sentence, then the names one by
        // one, then each name struck out, and only then the rest.
        var settleAt = wait + typing * AppStyle.Recap.settleAfterTyping
        if case .uninstalledApps(let apps) = fact {
            let names = Double(min(apps.count, AppStyle.Recap.namesShown))
            let arriving = names * AppStyle.Recap.nameArrives
            let striking = names * AppStyle.Recap.nameStruck
            let namesAt = wait + typing + AppStyle.Recap.stepPause
            let strikeAt = namesAt + arriving + AppStyle.Recap.stepPause
            step(namesAt, .linear(duration: arriving), turn: turn) { namesShown = 1 }
            step(strikeAt, .linear(duration: striking), turn: turn) { namesStruck = 1 }
            settleAt = strikeAt + striking + AppStyle.Recap.stepPause / 2
        }
        // The tally counts out a square at a time once the sentence is typed.
        if case .situationship(let offender) = fact {
            let counting = min(
                AppStyle.Recap.tallyLongest,
                Double(offender.times) * AppStyle.Recap.tallySquareArrives
            )
            let tallyAt = wait + typing + AppStyle.Recap.stepPause / 2
            step(tallyAt, .linear(duration: counting), turn: turn) { namesShown = 1 }
            settleAt = tallyAt + counting + AppStyle.Recap.stepPause / 2
        }
        step(settleAt, .easeInOut(duration: AppStyle.Recap.settleDuration), turn: turn) { settled = 1 }
    }

    var body: some View {
        let text = YearRecapCopy.text(for: fact, in: recap, diskBytes: diskBytes)
        // The lines around the headline fade early in the leaving.
        let around = max(0, 1 - leaving / AppStyle.Recap.wordsLeaveFadeShare)
        // Leaving, the icon shrinks a little as it fades with the lines around it.
        let iconLeaving = 1 - (1 - AppStyle.Recap.Metrics.factIconLeavesTo) * min(1, leaving / AppStyle.Recap.wordsLeaveFadeShare)
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)

            if let icon = appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: metrics.factIcon, height: metrics.factIcon)
                    .shadow(
                        color: AppColors.Recap.cardShadow,
                        radius: metrics.factIconShadowRadius, x: 0, y: metrics.factIconShadowOffset
                    )
                    // It springs in: small and turned over, then upright at its tilt.
                    .rotationEffect(.degrees(
                        AppStyle.Recap.Metrics.factIconArrivesAngle
                            + (AppStyle.Recap.Metrics.factIconAngle - AppStyle.Recap.Metrics.factIconArrivesAngle) * iconShown
                    ))
                    .scaleEffect(
                        (AppStyle.Recap.Metrics.factIconArrivesFrom
                            + (1 - AppStyle.Recap.Metrics.factIconArrivesFrom) * iconShown) * iconLeaving,
                        anchor: .bottomLeading
                    )
                    .opacity(min(1, iconShown * 3) * around)
                    .padding(.bottom, metrics.factIconBelow)
                    .accessibilityHidden(true)
            }

            if let figure = text.figure {
                HStack(alignment: .lastTextBaseline, spacing: metrics.figureUnitGap) {
                    // A whole figure counts up. One with a fraction, such as
                    // "1.4" for terabytes, is shown as it is.
                    // The counting view stays in place once it has finished. Swapping
                    // it for plain text at the end would end the count at its
                    // first frame: the number would sit at 0 and then fade to the total.
                    if let whole = Double(figure.value), whole == whole.rounded() {
                        YearRecapCountingText(
                            progress: counted, total: whole,
                            pacing: countTrickles ? YearRecapCountPacing(total: whole) : nil,
                            leaving: leaving,
                            style: metrics.figure
                        )
                    } else {
                        Text(verbatim: figure.value)
                            .font(metrics.figure)
                    }
                    Text(verbatim: figure.unit)
                        .font(metrics.figureUnit)
                        .opacity(unitShown * around)
                }
                .foregroundStyle(AppColors.Recap.ink)
                .opacity(figureShown)
                .lineLimit(1)
                .fixedSize()
                .padding(.top, metrics.figureTrimTop)
                .padding(.bottom, metrics.figureTrimBottom)
                .padding(.bottom, metrics.headlineAfterFigureGap)
            }

            YearRecapTypedHeadline(
                marked: text.headline,
                style: text.figure == nil ? metrics.headline : metrics.headlineAfterFigure,
                smallStyle: text.figure == nil ? metrics.headlineSmall : metrics.headlineAfterFigureSmall,
                width: metrics.textWidth,
                reveal: typed * (1 - leaving)
            )

            extras
                // The names and the tally bring themselves in, a piece at a time.
                .opacity((extrasPlayThemselves ? 1 : settled) * around)

            // Figures outside the pixel face are SF Rounded, as everywhere in Purge.
            Text(figures: YearRecapCopy.gluingLastWords(text.sub), style: metrics.sub)
                .foregroundStyle(AppColors.Recap.secondary)
                .lineSpacing(metrics.subLineGap)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: metrics.subMaxWidth, alignment: .leading)
                .padding(.top, metrics.subGap)
                .opacity(settled * around)

            YearRecapFooter(year: recap.year, metrics: metrics)
        }
        .onAppear { playIn(text) }
        .onChange(of: isCovered) { covered in
            guard countsWhenUncovered else { return }
            // Worked out here and passed on: the state does not read back
            // its new value until the next update.
            let turn = turns + 1
            turns = turn
            if covered {
                // Back to zero once the cover has closed over it, unless it
                // has been opened again in the meantime.
                recapAfter(AppStyle.Recap.unzipDuration) {
                    guard turns == turn else { return }
                    counted = 0
                    typed = 0
                    settled = 0
                    unitShown = 0
                }
            } else {
                // The count starts as soon as the rows have parted far enough
                // to show the zero. The words wait for the total.
                let typeAt = playFigure(
                    text, from: AppStyle.Recap.unzipDuration * AppStyle.Recap.coverCountStartShare, turn: turn
                )
                let typing = min(
                    AppStyle.Recap.typingLongest,
                    Double(text.plainHeadline.count) * AppStyle.Recap.typingPerCharacter
                )
                step(typeAt, .linear(duration: typing), turn: turn) { typed = 1 }
                step(
                    typeAt + typing * AppStyle.Recap.settleAfterTyping,
                    .easeInOut(duration: AppStyle.Recap.settleDuration), turn: turn
                ) { settled = 1 }
            }
        }
        .frame(
            width: metrics.textWidth,
            height: metrics.height - metrics.artworkTop - metrics.outerInset,
            alignment: .bottomLeading
        )
        .offset(x: metrics.textLeading, y: metrics.artworkTop)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var extras: some View {
        switch fact {
        case .situationship(let offender):
            YearRecapTally(
                count: offender.times, color: color(named: offender.name), metrics: metrics,
                shown: namesShown
            )
            .padding(.top, metrics.extrasGap)
        case .uninstalledApps(let apps):
            YearRecapStruckNames(apps: apps, metrics: metrics, shown: namesShown, struck: namesStruck, more: settled)
                .padding(.top, metrics.extrasGap)
        case .total, .freeloader, .biggestItem, .busiestDay:
            EmptyView()
        }
    }

    private func color(named name: String) -> Color {
        // A name with no band of its own takes the colour the mosaic marks it in.
        let band = recap.bands.first { $0.kind == .named && $0.name == name }
        return band.map { recap.bandColor($0).fill } ?? AppColors.Recap.carved.fill
    }


}

/// The line and the brand under every screen's words.
private struct YearRecapFooter: View {
    let year: Int
    let metrics: AppStyle.Recap.Metrics

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.footerPadding) {
            Rectangle()
                .fill(AppColors.Recap.hairline)
                .frame(height: metrics.hairline)
            // "2026.zip by Purge": the recap first, then who made it. Two
            // names either side of a rule said nothing about how they relate.
            HStack(alignment: .center, spacing: 0) {
                Text(verbatim: YearRecapCopy.title(year: year))
                    .font(metrics.footerTitle)
                    .foregroundStyle(AppColors.Recap.ink)
                Text(YearRecapCopy.by)
                    .font(metrics.footerBy)
                    .foregroundStyle(AppColors.Recap.faded)
                    .padding(.leading, metrics.footerByLeading)
                    .padding(.trailing, metrics.footerByTrailing)
                YearRecapAppIcon(size: metrics.footerIcon)
                Text(verbatim: YearRecapCopy.brand)
                    .font(metrics.footerBrand)
                    .foregroundStyle(AppColors.Recap.ink)
                    .padding(.leading, metrics.footerIconGap)
            }
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.top, metrics.footerGap)
        .accessibilityHidden(true)
    }
}

// MARK: - Thank-you

/// A short note from the person who made Purge, in the year it came out. It
/// types its headline in like a fact, then the rest arrives a piece at a
/// time: the two paragraphs and the signature.
private struct YearRecapThanksColumn: View {
    let recap: YearRecap
    let metrics: AppStyle.Recap.Metrics

    /// How far the headline has typed, 0 to 1.
    @State private var typed: Double
    /// How many of the three pieces under it have arrived.
    @State private var arrived: Int
    private let playsIn: Bool

    /// A drawn signature, when the asset catalog has one. Until then the name
    /// is set in a handwriting face.
    private static let signatureAsset = "RecapSignature"

    init(recap: YearRecap, metrics: AppStyle.Recap.Metrics, playsIn: Bool) {
        self.recap = recap
        self.metrics = metrics
        self.playsIn = playsIn
        _typed = State(initialValue: playsIn ? 0 : 1)
        _arrived = State(initialValue: playsIn ? 0 : 3)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)

            YearRecapTypedHeadline(
                marked: YearRecapCopy.thanksHeadline,
                style: metrics.headlineAfterFigure,
                smallStyle: metrics.headlineAfterFigureSmall,
                width: metrics.textWidth,
                reveal: typed
            )

            paragraph(YearRecapCopy.thanksStory)
                .padding(.top, metrics.thanksLineGap)
                .opacity(arrived >= 1 ? 1 : 0)

            paragraph(YearRecapCopy.thanksClosing)
                .padding(.top, metrics.thanksParagraphGap)
                .opacity(arrived >= 2 ? 1 : 0)

            signature
                .padding(.top, metrics.thanksWordGap)
                .padding(.bottom, metrics.thanksFooterGap)
                .opacity(arrived >= 3 ? 1 : 0)

            YearRecapFooter(year: recap.year, metrics: metrics)
        }
        .onAppear(perform: playIn)
        .frame(
            width: metrics.textWidth,
            height: metrics.height - metrics.artworkTop - metrics.outerInset,
            alignment: .bottomLeading
        )
        .offset(x: metrics.textLeading, y: metrics.artworkTop)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(YearRecapCopy.thanksHeadline.replacingOccurrences(of: "**", with: "")) \(YearRecapCopy.thanksStory) \(YearRecapCopy.thanksClosing) \(YearRecapCopy.signature)"
        )
    }

    private func paragraph(_ text: String) -> some View {
        Text(verbatim: YearRecapCopy.gluingLastWords(text))
            .font(metrics.thanksLine)
            .foregroundStyle(AppColors.Recap.secondary)
            .lineSpacing(metrics.thanksLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: metrics.thanksMaxWidth, alignment: .leading)
    }

    @ViewBuilder
    private var signature: some View {
        if let drawn = NSImage(named: Self.signatureAsset) {
            HStack(alignment: .center, spacing: metrics.heartGap) {
                Image(nsImage: drawn)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: metrics.signatureHeight)
                    .foregroundStyle(AppColors.Recap.ink)
                // A small red heart, plain and a little lopsided.
                Image("RecapHeart")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: metrics.heartHeight)
                    .foregroundStyle(AppColors.Recap.heart)
                    .accessibilityHidden(true)
            }
        } else {
            Text(verbatim: "- \(YearRecapCopy.signature)")
                .font(metrics.signature)
                .foregroundStyle(AppColors.Recap.ink)
                .frame(height: metrics.signatureHeight, alignment: .leading)
                // The capital's flourish reaches back past the text's edge.
                .padding(.leading, metrics.signatureInset)
        }
    }

    private func playIn() {
        guard playsIn else { return }
        // The last fact's words have left by the time this appears.
        let wait = 0.0
        let typing = min(
            AppStyle.Recap.typingLongest,
            Double(YearRecapCopy.thanksHeadline.count) * AppStyle.Recap.typingPerCharacter
        )
        recapAnimated(after: wait, .linear(duration: typing)) { typed = 1 }
        for line in 1...3 {
            let delay = wait + typing + Double(line - 1) * AppStyle.Recap.thanksStepDelay
            recapAnimated(after: delay, .easeOut(duration: AppStyle.Recap.thanksLineArrives)) {
                arrived = line
            }
        }
    }
}

/// The first few apps the user removed, then how many more, wrapped like a
/// sentence. A name of several words stays together.
///
/// It plays in two steps: the names arrive one by one, then a line is drawn
/// through each in turn, from its leading edge to its trailing edge.
private struct YearRecapStruckNames: View, Animatable {
    let apps: YearRecap.UninstalledApps
    let metrics: AppStyle.Recap.Metrics
    /// How many of the names have arrived, and how many are struck out, 0 to 1.
    var shown: Double
    var struck: Double
    /// How far in "and 45 more." has faded, 0 to 1.
    var more: Double

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(shown, AnimatablePair(struck, more)) }
        set {
            shown = newValue.first
            struck = newValue.second.first
            more = newValue.second.second
        }
    }

    /// One name's share of a step that runs through `total` names in turn, 0 to 1.
    private static func share(_ progress: Double, at index: Int, of total: Int) -> Double {
        min(1, max(0, progress * Double(total) - Double(index)))
    }

    var body: some View {
        let names = Array(apps.names.prefix(AppStyle.Recap.namesShown))
        let rest = apps.count - names.count
        YearRecapFlow(itemGap: metrics.namesGap, lineGap: metrics.namesLineGap) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                let arrived = Self.share(shown, at: index, of: names.count)
                let line = Self.share(struck, at: index, of: names.count)
                // The name fades back along with the line: the part the line
                // has crossed is in the lighter colour, the part ahead of it is
                // not yet, and the two blend into each other just behind the
                // line's tip. Two copies, each faded out where the other fades in.
                let feather = AppStyle.Recap.strikeFeather
                let tip = line * (1 + feather)
                let from = min(1, max(0, tip - feather))
                let to = min(1, max(0, tip))
                Text(verbatim: name)
                    .font(metrics.names)
                    .foregroundStyle(AppColors.Recap.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .mask(LinearGradient(
                        stops: [.init(color: .clear, location: from), .init(color: .black, location: to)],
                        startPoint: .leading, endPoint: .trailing
                    ))
                    .overlay {
                        Text(verbatim: name)
                            .font(metrics.names)
                            .foregroundStyle(AppColors.Recap.faded)
                            .lineLimit(1)
                            .fixedSize()
                            .mask(LinearGradient(
                                stops: [.init(color: .black, location: from), .init(color: .clear, location: to)],
                                startPoint: .leading, endPoint: .trailing
                            ))
                    }
                    .overlay(alignment: .leading) {
                        // The line's leading end fades in over a short stretch, so
                        // it draws on softly. The stretch has passed the end of the
                        // name by the time the line is whole.
                        let tipFeather = AppStyle.Recap.strikeTipFeather
                        let lineTip = line * (1 + tipFeather)
                        GeometryReader { proxy in
                            Rectangle()
                                .fill(AppColors.Recap.faded)
                                .frame(width: proxy.size.width, height: metrics.strikeWidth)
                                .mask(LinearGradient(
                                    stops: [
                                        .init(color: .black, location: min(1, max(0, lineTip - tipFeather))),
                                        .init(color: .clear, location: min(1, max(0, lineTip))),
                                    ],
                                    startPoint: .leading, endPoint: .trailing
                                ))
                                .offset(y: proxy.size.height * AppStyle.Recap.strikeHeightShare)
                        }
                    }
                    .opacity(arrived)
            }
            if rest > 0 {
                Text(figures: YearRecapCopy.moreApps(rest), style: metrics.namesMore)
                    .foregroundStyle(AppColors.Recap.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .opacity(more)
            }
        }
        .frame(maxWidth: metrics.textWidth, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(apps.names.formatted(.list(type: .and)))
    }
}

/// Lays its pieces out left to right and wraps them like words.
private struct YearRecapFlow: Layout {
    let itemGap: CGFloat
    let lineGap: CGFloat

    private func lines(_ subviews: Subviews, width: CGFloat) -> [[(index: Int, size: CGSize)]] {
        var lines: [[(index: Int, size: CGSize)]] = [[]]
        var used: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = (lines[lines.count - 1].isEmpty ? 0 : itemGap) + size.width
            if used + needed > width, !lines[lines.count - 1].isEmpty {
                lines.append([])
                used = 0
            }
            used += (lines[lines.count - 1].isEmpty ? 0 : itemGap) + size.width
            lines[lines.count - 1].append((index, size))
        }
        return lines.filter { !$0.isEmpty }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lines = lines(subviews, width: width)
        var height: CGFloat = 0
        var widest: CGFloat = 0
        for line in lines {
            let lineHeight: CGFloat = line.map(\.size.height).max() ?? 0
            let itemsWidth: CGFloat = line.reduce(0) { $0 + $1.size.width }
            height += lineHeight
            widest = max(widest, itemsWidth + itemGap * CGFloat(max(0, line.count - 1)))
        }
        height += lineGap * CGFloat(max(0, lines.count - 1))
        // It takes the width it was offered, so the lines break the same way
        // when the pieces are placed as when they were measured.
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = bounds.minX
            let height = line.map(\.size.height).max() ?? 0
            for item in line {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + height - item.size.height),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + itemGap
            }
            y += height + lineGap
        }
    }
}

/// The day graph, filling itself in when it arrives. Every row grows at the
/// same pace, the busiest one in its colour from its first square, so it is
/// the one still growing after the others have stopped.
private struct YearRecapPlayedDayGraph: View {
    let day: YearRecap.BusiestDay
    let metrics: AppStyle.Recap.Metrics

    @State private var grown: Double
    /// Seconds into the light that runs along the busiest row once it is full.
    @State private var shine: Double = 0
    private let playsIn: Bool

    init(day: YearRecap.BusiestDay, metrics: AppStyle.Recap.Metrics, playsIn: Bool) {
        self.day = day
        self.metrics = metrics
        self.playsIn = playsIn
        _grown = State(initialValue: playsIn ? 0 : 1)
    }

    var body: some View {
        YearRecapDayGraph(day: day, metrics: metrics, grown: grown, shine: shine)
            .onAppear {
                guard playsIn else { return }
                recapAnimated(
                    after: AppStyle.Recap.pageTurnDuration, .easeOut(duration: AppStyle.Recap.dayGraphGrowDuration)
                ) { grown = 1 }
                // Then the light, once, at an even pace. It ends past the
                // last square, where nothing is lit.
                let crossing = YearRecapDayGraph.shineDuration(squares: day.cleansByWeekday.max() ?? 0)
                let shineAt = AppStyle.Recap.pageTurnDuration + AppStyle.Recap.dayGraphGrowDuration
                    + AppStyle.Recap.shinePause
                recapAnimated(after: shineAt, .linear(duration: crossing)) { shine = crossing }
            }
    }
}
