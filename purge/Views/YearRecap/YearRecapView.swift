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
func recapAfter(_ seconds: Double, _ change: @escaping () -> Void) {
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
