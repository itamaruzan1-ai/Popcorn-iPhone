import AVFoundation
import SwiftUI
import Translation

/// Opens the player over everything.
@MainActor
final class PlayerCenter: ObservableObject {
    static let shared = PlayerCenter()
    @Published var request: PlayRequest?
    @Published var settings = false
    @Published var noAddons: MediaMatch?
    weak var model: PlayerModel?                // what plays now

    func play(_ m: MediaMatch, episode: Episode? = nil, choose: Bool = false, at: Double? = nil) {
        Haptics.click()
        guard AddonStore.shared.addons.contains(where: \.on) else {
            noAddons = m
            return
        }
        request = PlayRequest(match: m, episode: episode, choose: choose, at: at)
    }
    /// What played on another device goes on here.
    func go(_ r: PlayRequest) {
        Haptics.strong()
        settings = false
        guard request != nil else { return request = r }
        // Another film is open: it leaves first.
        model?.closing = true
        Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            request = r
        }
    }
}

extension View {
    /// The player, the settings, and what to do before there are add-ons.
    func playerHost() -> some View { modifier(PlayerHost()) }
}

private struct PlayerHost: ViewModifier {
    @ObservedObject private var center = PlayerCenter.shared
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) { TVNowBar().padding(.bottom, 74) }
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: TVLink.shared.now)
            .task(id: phase) {
                // What the TV did meanwhile, and what it plays now. Only while someone looks.
                TVLink.shared.present(phase == .active)
                Buzz.shared.present(phase == .active)
                if phase == .active { try? await Task.sleep(nanoseconds: 1_500_000_000) }      // the others are found first
                while phase == .active && !Task.isCancelled {
                    if center.request == nil { await TVLink.shared.sync() }
                    try? await Task.sleep(nanoseconds: 25_000_000_000)
                }
            }
            // While a source is being chosen the page it was asked from stays behind the list.
            .fullScreenCover(item: $center.request) { r in PlayerPage(request: r).presentationBackground { if !r.choose { Color.black } } }
            .sheet(isPresented: $center.settings) { SettingsPage() }
            .modifier(TVRemoteHost())
            .alert("עוד אין תוספים", isPresented: Binding(get: { center.noAddons != nil }, set: { if !$0 { center.noAddons = nil } }), presenting: center.noAddons) { m in
                Button("הוספת תוסף") { center.settings = true }
                Button("פתיחה ב-Nuvio") { Handoff.shared.toPhone(m) }
                Button("ביטול", role: .cancel) {}
            } message: { _ in
                Text("הנגן של פופקורן מקבל את הסרטונים מהתוספים שמוסיפים בהגדרות.")
            }
    }
}

/// A light, with no buttons in it: the engine's own picture.
private struct EngineSurface: UIViewRepresentable {
    let engine: any PlayerEngine
    func makeUIView(context: Context) -> UIView {
        let v = Frame()
        v.backgroundColor = .black
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        let mine = engine.view
        guard mine.superview !== v else { return }
        v.subviews.forEach { $0.removeFromSuperview() }
        v.addSubview(mine)
        v.setNeedsLayout()
    }
    private final class Frame: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            subviews.forEach { $0.frame = bounds }
        }
    }
}

private func clockText(_ s: Double) -> String {
    let t = Int(max(0, s.isFinite ? s : 0))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

struct PlayerPage: View {
    @StateObject private var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var shown = true             // the keys
    @State private var locked = false
    @State private var sheet: Panel?
    @State private var hiding: Task<Void, Never>?
    @State private var hand: Hand?              // what a finger is doing now
    @State private var flash: (forward: Bool, seconds: Double, id: Int)?
    @State private var fast = false
    @State private var light: CGFloat?          // the phone's own brightness, to give back
    @State private var curtain = true           // the popcorn, until the film is really there
    @State private var lain = false
    @State private var chosen = false           // the screen was turned with the key, so it stays that way
    @State private var offer: Offer?            // the phone was turned since: should the film follow?
    @State private var offers = 0
    private struct Offer: Equatable { let wide: Bool, angle: Double }
    @State private var arrived = false          // "הכתוביות נטענו"
    @State private var told = 0
    @State private var before = 1.0             // the speed before a long press

    @State private var fastLocked = false
    @State private var presses = 0
    @State private var turnsBefore: UIInterfaceOrientationMask?      // which ways the film could turn before the screen was locked
    @State private var press: LongPress?        // the way down to the lock
    struct LongPress { let at: CGPoint; var high: CGFloat = 0; var pull: CGFloat = 0; var shut = false; var freeing = false; var calm = false }
    @State private var beside = false           // there is room for a panel next to the picture
    /// The sources are a long list, and stand beside the film. The rest is small and floats over it.
    private var card: Panel? { beside && !picking && sheet == .sources ? sheet : nil }
    private var menu: Panel? { sheet == .words || sheet == .sound || sheet == .devices ? sheet : nil }
    private var keysOn: Bool { shown && !locked && !curtain && card == nil && sheet != .episodes }

    enum Panel: String, Identifiable { case sources, words, sound, episodes, devices; var id: String { rawValue } }
    private struct Hand { var kind: Kind; var from: Double; var now: Double; enum Kind { case seek, light, volume } }

    @State private var picking: Bool             // only the list of sources, and nothing of the player yet

    init(request: PlayRequest) {
        _model = StateObject(wrappedValue: PlayerModel(request))
        _picking = State(initialValue: request.choose)
    }

    var body: some View {
        GeometryReader { g in
            ZStack {
                VolumeKnob().frame(width: 100, height: 30).clipped().allowsHitTesting(false)       // under the picture, where nobody sees it
                Color.black
                if let e = model.engine { EngineSurface(engine: e) }
                if !model.floating && !model.standing { Words(clock: model.clock, style: model.style, screen: g.size, lifted: keysOn && model.stage == .on, strip: sheet == .episodes, tight: menu != nil, over: menu != nil && !beside, sample: model.styling)
                        .padding(.trailing, card != nil ? Self.cardSize(g.size).width + 24 : menu != nil && beside ? menuRoom(290) : 0)
                        .animation(.easeInOut(duration: 0.32), value: menu) }
                FingerPad(tell: finger).accessibilityHidden(true)
                if model.waiting && model.stage == .on { Filling(clock: model.clock, net: model.net)
                        // While the keys are shown the words stand above them, near the middle.
                        .offset(y: keysOn && g.size.width > g.size.height ? -g.size.height * 0.2 : 0)
                        .animation(.spring(response: 0.42, dampingFraction: 0.9), value: keysOn) }
                feedback
                // Always there, and only fades: what is taken off the page goes at once, and that hurts the eyes.
                keys(g.size, Self.edges)
                    .environment(\.keysOn, keysOn)
                    .modifier(FadeOut(on: keysOn))
                    .animation(.easeInOut(duration: 0.38), value: keysOn)
                    .allowsHitTesting(keysOn)
                    .accessibilityHidden(!keysOn)
                if let p = press { FastTrack(press: p, rate: model.rate).transition(.opacity) }
                if fastLocked && press == nil { lockedSpeed.transition(.scale(scale: 0.6).combined(with: .opacity)) }
                if locked && shown { unlock.transition(.opacity) }
                if curtain && !picking { WaitingShow(model: model, choose: { sheet = .sources }, episodes: { sheet = .episodes }, close: leave, turn: lie) { curtain = false; rest() } }
                if arrived { wordsNote.transition(.scale(scale: 0.8).combined(with: .opacity)) }
                if let r = model.remark, !curtain { remark(r) }
                if let o = offer { offered(o, g.size) }
                if let s = model.upNext, let n = model.next, !curtain, sheet == nil { nextCard(n, s, g.size) }
                if let s = model.skip, model.upNext == nil, !curtain, sheet == nil, !locked { skipKey(s, g.size) }
                if model.suggests, let why = model.poor, model.upNext == nil, !curtain, sheet == nil, !locked { translateCard(why, g.size) }
                if let p = card { sidePanel(p, g.size) }
                if let m = menu { smallMenu(m, g.size) }
                if sheet == .episodes { episodes(g.size) }
            }
            .onChange(of: g.size, initial: true) { _, s in beside = Pad.on || s.width > s.height }
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: sheet)
            .animation(.spring(response: 0.42, dampingFraction: 0.84), value: model.upNext == nil)
            .animation(.spring(response: 0.42, dampingFraction: 0.84), value: model.suggests)
            .animation(.spring(response: 0.42, dampingFraction: 0.84), value: model.skip)
        }
        .ignoresSafeArea()
        .environment(\.layoutDirection, .leftToRight)       // time runs from left to right, also in Hebrew
        .background(Color.black.ignoresSafeArea())
        .opacity(picking ? 0 : 1)
        .allowsHitTesting(!picking)
        .accessibilityHidden(picking)
        .statusBarHidden(!shown)
        .persistentSystemOverlays(shown ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .sheet(isPresented: Binding(get: { sheet == .sources && (!beside || picking) }, set: { if !$0 && (!beside || picking) { sheet = nil } }), onDismiss: { if picking { leave() } else { rest() } }) {
            SourcesPanel(model: model) { sheet = nil; rest() }
                .environment(\.layoutDirection, .rightToLeft)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
        .onAppear {
            if !Pad.on { PopcornDelegate.turns = [.landscape, .portrait] }
            if picking { sheet = .sources }
            rest()
        }
        .onAppear { UIDevice.current.beginGeneratingDeviceOrientationNotifications() }
        .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in phoneTurned() }
        .onChange(of: keysOn) { _, on in if on { model.peekReady() } }
        .onChange(of: model.wordsHere) { _, _ in tellWords() }
        .onChange(of: curtain) { _, on in if !on { tellWords() } }
        .onChange(of: model.closing) { _, on in if on { leave() } }
        .onChange(of: locked) { _, on in
            if on {
                turnsBefore = PopcornDelegate.turns
                switch UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.interfaceOrientation {
                case .landscapeLeft: PopcornDelegate.hold(.landscapeLeft)
                case .landscapeRight: PopcornDelegate.hold(.landscapeRight)
                case .portraitUpsideDown: PopcornDelegate.hold(.portraitUpsideDown)
                default: PopcornDelegate.hold(.portrait)
                }
            } else if let t = turnsBefore { turnsBefore = nil; PopcornDelegate.hold(t) }
        }
        .translationTask(model.translation) { session in await model.translate(with: session) }
        .onChange(of: model.paused) { _, on in if on { withAnimation { shown = true } } else { rest() } }
        .onChange(of: model.stage) { _, s in
            if s == .choosing { sheet = .sources } else if s != .looking, picking {
                // One was chosen, or there is none: from here on it is the player.
                if beside { sheet = nil }
                withAnimation(.easeOut(duration: 0.35)) { picking = false }
                if case .trouble = s { sheet = nil }
            }
            if s == .on { rest() } else { curtain = true; if menu != nil { sheet = nil } }
        }
    }

    private func away() { sheet = nil; rest() }
    private func menuRoom(_ width: CGFloat) -> CGFloat { max(20, max(Self.edges.left, Self.edges.right) + 12) + width + 12 }
    /// Anywhere outside puts it away.
    private var outside: some View { Color.black.opacity(0.001).onTapGesture(perform: away).accessibilityHidden(true) }

    /// Right above the two keys that open it. The film and the keys stay as they are.
    private func smallMenu(_ p: Panel, _ size: CGSize) -> some View {
        let wide = size.width > size.height, side = max(20, max(Self.edges.left, Self.edges.right) + (wide ? 12 : 0)), foot = wide ? 78 : Self.edges.bottom + 64
        let top = wide ? 74 : Self.edges.top + 58
        return ZStack(alignment: p == .devices ? .topTrailing : .bottomTrailing) {
            outside
            if p == .devices {
                DevicesMenu(model: model, gone: leave)
                    .environment(\.layoutDirection, .rightToLeft)
                    .frame(width: 290)
                    .frame(maxHeight: min(420, size.height - top - 18), alignment: .top)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.trailing, side)
                    .padding(.top, top)
            } else { Group { if p == .words { WordsMenu(model: model) } else { SoundMenu(model: model) } }
                .environment(\.layoutDirection, .rightToLeft)
                .frame(width: 290)
                .frame(maxHeight: min(460, size.height - foot - 18), alignment: .bottom)       // below the name of the film
                .fixedSize(horizontal: true, vertical: false)
                .padding(.trailing, side)
                .padding(.bottom, foot)
            }
        }
        .frame(width: size.width, height: size.height)
        .transition(.scale(scale: 0.6, anchor: UnitPoint(x: p == .devices ? 0.8 : 0.92, y: p == .devices ? 0.1 : 0.86)).combined(with: .opacity))
    }

    private func episodes(_ size: CGSize) -> some View {
        ZStack(alignment: .bottom) {
            outside
            LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.88)], startPoint: .top, endPoint: .bottom)
                .frame(height: min(size.height, Pad.size(330))).allowsHitTesting(false)
            EpisodeStrip(model: model, side: max(20, max(Self.edges.left, Self.edges.right) + 4), close: away)
                .padding(.bottom, max(14, Self.edges.bottom))
                .environment(\.layoutDirection, .rightToLeft)
        }
        .frame(width: size.width, height: size.height)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private static func cardSize(_ s: CGSize) -> CGSize {
        CGSize(width: min(Pad.on ? 430 : 370, s.width * 0.46), height: min(640, s.height - (Pad.on ? 120 : 24)))
    }
    /// The film goes on beside it. A tap on the film puts it away.
    private func sidePanel(_ p: Panel, _ size: CGSize) -> some View {
        let c = Self.cardSize(size), side = max(16, max(Self.edges.left, Self.edges.right) - 12)
        return ZStack(alignment: .trailing) {
            outside
            SourcesPanel(model: model) { sheet = nil; rest() }
                .environment(\.closePanel, away)
                .environment(\.layoutDirection, .rightToLeft)
                .scrollContentBackground(.hidden)
                .frame(width: c.width, height: c.height)
                .glassCard(28)
                .padding(.trailing, side)
        }
        .frame(width: size.width, height: size.height)
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    /// A small sign that the words are here, once for every file, and not before the film is.
    private func tellWords() {
        guard !curtain, model.wordsHere > told else { return }
        told = model.wordsHere
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { arrived = true }
        Task {
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            withAnimation(.easeOut(duration: 0.25)) { arrived = false }
        }
    }
    private var wordsNote: some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "captions.bubble.fill").symbolEffect(.bounce, value: arrived)
                Text("הכתוביות נטענו")
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.green)
            }
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 18).frame(height: 42).plateKey(Capsule())
            .padding(.bottom, 130)
        }
        .environment(\.layoutDirection, .rightToLeft)
        .allowsHitTesting(false)
    }

    /// With the key. From then on the phone may be turned as one likes, and the film stays as it was put.
    private func turnTo(_ wide: Bool) {
        chosen = true
        withAnimation(.easeOut(duration: 0.15)) { offer = nil }
        PopcornDelegate.turn(wide ? .landscape : .portrait, now: wide ? .landscapeRight : .portrait)
    }
    /// It doesn't turn by itself any more, but asks for a moment.
    private func phoneTurned() {
        let o = UIDevice.current.orientation
        guard chosen, !Pad.on, o == .portrait || o.isLandscape else { return }
        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation ?? .portrait
        offers += 1
        guard o.isLandscape != screen.isLandscape, !locked, !curtain else { return withAnimation(.easeOut(duration: 0.2)) { offer = nil } }
        // It stands straight for whoever holds the phone, and not for the film.
        let angle: Double = screen.isLandscape ? (screen == .landscapeRight ? -90 : 90) : (o == .landscapeLeft ? 90 : -90)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { offer = Offer(wide: o.isLandscape, angle: angle) }
        let mine = offers
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if mine == offers { withAnimation(.easeOut(duration: 0.25)) { offer = nil } }
        }
    }
    /// The next episode is about to begin: now, or not at all.
    private func skipKey(_ s: Skips.Span, _ size: CGSize) -> some View {
        let wide = size.width > size.height
        return Text(s.part.rawValue).font(.system(size: 15, weight: .semibold)).foregroundStyle(.black)
            .padding(.horizontal, 20).frame(height: 42).background(Capsule().fill(.white)).shadow(color: .black.opacity(0.35), radius: 10, y: 3)
            .press(s.part.rawValue) { model.skipIt() }
            .padding(.trailing, max(20, Self.edges.right + (wide ? 12 : 0)))
            .padding(.bottom, keysOn ? (wide ? 96 : Self.edges.bottom + 150) : (wide ? 30 : Self.edges.bottom + 44))
            .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
            .animation(.easeInOut(duration: 0.3), value: keysOn)
            .transition(.opacity)
    }

    private func nextCard(_ e: Episode, _ seconds: Int, _ size: CGSize) -> some View {
        let wide = size.width > size.height
        // Small, in the corner: the end of the film is still watched.
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text("הפרק הבא").font(.system(size: 12, weight: .semibold))
                Text(seconds == 1 ? "בעוד שנייה" : "בעוד \(seconds) שניות").font(.system(size: 11)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                    .contentTransition(.numericText(countsDown: true)).animation(.easeOut(duration: 0.25), value: seconds)
            }
            .foregroundStyle(.white)
            .frame(width: 74, alignment: .leading)
            Text("עכשיו").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                .padding(.horizontal, 13).frame(height: 32).background(Capsule().fill(.white))
                .frame(height: 44).contentShape(Rectangle())
                .press("לפרק הבא עכשיו, \(e.name ?? e.label)") { model.goNow() }
            Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(Circle().fill(.white.opacity(0.16)))
                .frame(height: 44).contentShape(Rectangle())
                .press("ביטול, להישאר בפרק הזה") { model.stay() }
        }
        .padding(.leading, 16).padding(.trailing, 7)
        .frame(height: 46)
        .environment(\.layoutDirection, .rightToLeft)
        .fixedSize()
        .glassCard(23)
        .padding(.trailing, max(20, Self.edges.right + (wide ? 12 : 0)))
        .padding(.bottom, keysOn ? (wide ? 96 : Self.edges.bottom + 150) : (wide ? 26 : Self.edges.bottom + 40))
        .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
        .animation(.easeInOut(duration: 0.3), value: keysOn)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The Hebrew that was found is poor: a better one can be made.
    private func translateCard(_ why: String, _ size: CGSize) -> some View {
        let wide = size.width > size.height
        return HStack(spacing: 10) {
            Image(model.maker.plain).resizable().scaledToFit().frame(width: 20, height: 20).foregroundStyle(.white).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("לתרגם אוטומטית?").font(.system(size: 13, weight: .semibold))
                Text(why).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.72)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white)
            Text("לתרגם").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                .padding(.horizontal, 13).frame(height: 32).background(Capsule().fill(.white))
                .frame(height: 44).contentShape(Rectangle())
                .press("לתרגם את הכתוביות אוטומטית. \(why)") { model.accept() }
            Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(Circle().fill(.white.opacity(0.16)))
                .frame(height: 44).contentShape(Rectangle())
                .press("להישאר עם הכתוביות האלה") { model.decline() }
        }
        .padding(.leading, 16).padding(.trailing, 7)
        .frame(height: 50)
        .environment(\.layoutDirection, .rightToLeft)
        .frame(maxWidth: min(400, size.width - 32))
        .fixedSize(horizontal: true, vertical: true)
        .glassCard(25)
        // Over the picture, where there are no words and no keys.
        .padding(.top, keysOn ? (wide ? 84 : Self.edges.top + 110) : (wide ? 22 : Self.edges.top + 20))
        .frame(width: size.width, height: size.height, alignment: .top)
        .animation(.easeInOut(duration: 0.3), value: keysOn)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func offered(_ o: Offer, _ size: CGSize) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "rotate.right")
            Text(o.wide ? "לסובב לרוחב" : "לסובב לאורך")
        }
        .environment(\.layoutDirection, .rightToLeft)
        .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
        .padding(.horizontal, 20).frame(height: 46).plateKey(Capsule())
        .press(o.wide ? "לסובב את הסרט לרוחב" : "לסובב את הסרט לאורך") { turnTo(o.wide) }
        .fixedSize()
        .rotationEffect(.degrees(o.angle))
        .offset(x: size.width * (o.angle < 0 ? 0.28 : -0.28))       // toward the hand
        .transition(.opacity)
    }

    /// Once, when the film begins, the picture lies down.
    private func lie() {
        guard !lain else { return }
        lain = true
        if Self.upright { PopcornDelegate.turn([.landscape, .portrait], now: .landscapeRight) }
    }
    private static var upright: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation.isPortrait ?? true
    }

    private func leave() {
        if let light { UIScreen.main.brightness = light }
        model.close()
        if Pad.on { PopcornDelegate.hold(.all) }
        PopcornDelegate.turn(.portrait)
        dismiss()
    }

    /// The keys leave by themselves while something plays.
    private func rest() {
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, !model.paused, sheet == nil, hand == nil, model.stage == .on else { return }
            shown = false
        }
    }

    // MARK: fingers

    /// A tap shows the keys, two on a side jump, a hand across seeks, up and down on the left is the light and on the right the volume,
    /// a long press runs at double speed, and two fingers fill the screen.
    private func finger(_ m: FingerPad.Move, _ size: CGSize) {
        if case .tap = m {
            shown.toggle()
            if shown { rest() }
            return
        }
        if case .hold(nil) = m {
            guard fast else { return }
            fast = false
            if !fastLocked, press?.freeing != true { model.rate = before }
            if press?.shut != true { withAnimation(.easeOut(duration: 0.22)) { press = nil } }
            return
        }
        if case .dropped = m {
            if let h = hand, h.kind == .seek { model.seek(h.now) }
            withAnimation(.easeOut(duration: 0.2)) { hand = nil }
            if shown { rest() }
            return
        }
        guard !locked, model.stage == .on else { return }
        switch m {
        case .twice(let x):
            if x < 0.35 { hop(-1) } else if x > 0.65 { hop(1) } else { Haptics.click(); model.toggle() }
        case .hold(let at?):
            guard !model.paused, hand == nil else { return }
            fast = true
            if !fastLocked {
                before = model.rate
                model.rate = 2
            }
            Buzz.shared.play(.hold)
            presses += 1
            let mine = presses
            // Locked already: the same way, up this time, sets it free.
            withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { press = LongPress(at: at, freeing: fastLocked) }
            // Whoever only wants to run through a scene isn't disturbed: the dots leave, and come back when the finger goes toward the lock.
            Task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if mine == presses, let p = press, !p.shut, p.pull < Self.dot { withAnimation(.easeOut(duration: 0.45)) { press?.calm = true } }
            }
        case .slide(let by):
            // Held and pulled down: it stays at double speed also without the finger. To the side: slower or faster.
            guard fast, press?.shut != true else { return }
            // Only how far down it goes counts, wherever on the screen it is: from the highest place it was at, so that going up first costs nothing.
            guard let p = press else { return }
            // On the way up it is counted from the lowest place.
            let high = p.freeing ? max(p.high, by.y) : min(p.high, by.y), was = p.pull
            let way = p.freeing ? min(78, max(28, p.at.y + high - 30)) : Self.way(p.at.y + high, size)
            let pull = min(1, max(0, ((p.freeing ? high - by.y : by.y - high) - 4) / way))
            withAnimation(.interactiveSpring(response: 0.16, dampingFraction: 0.86)) { press?.high = high; press?.pull = pull }
            if p.calm, pull >= Self.dot { withAnimation(.easeOut(duration: 0.18)) { press?.calm = false } }
            // A small tick at every dot.
            if pull < 1, Int(pull * 6) != Int(was * 6) { Buzz.shared.play(.notch(pull)) }
            if pull >= 1 {
                fastLocked = !p.freeing
                model.rate = p.freeing ? before : 2
                Buzz.shared.play(.lock)
                withAnimation(.spring(response: 0.28, dampingFraction: 0.5)) { press?.shut = true }
                // One sees it close, and then only the small sign is left.
                Task {
                    try? await Task.sleep(nanoseconds: 420_000_000)
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { press = nil }
                }
                return
            }
            guard !p.freeing, pull < 0.2, abs(by.x) > 50, abs(by.x) > abs(by.y) * 2 else { return }
            let v = min(4, max(0.5, 2 + (by.x / 45).rounded() * 0.25))
            if v != model.rate { Buzz.shared.play(.notch(0.4)); model.rate = v }
        case .pinch(let on):
            if model.filled != on { Buzz.shared.play(.notch(0.7)); model.filled = on; model.say(on ? "ממלא את המסך" : "התמונה המלאה") }
        case .drag(let from, let by, let first): drag(from, by, first, size)
        default: break
        }
    }

    /// How far the finger goes until it locks: a short pull of the thumb, and still shorter near the bottom of the screen, so it always gets there.
    private static let dot: CGFloat = 1 / 6
    private static func way(_ y: CGFloat, _ size: CGSize) -> CGFloat { min(78, max(28, size.height - y - 30)) }

    private func hop(_ sign: Double) {
        Buzz.shared.play(.hop(forward: sign > 0))
        let same = flash?.forward == (sign > 0)
        let seconds = (same ? flash?.seconds ?? 0 : 0) + Prefs.jump, id = (flash?.id ?? 0) + 1
        withAnimation(.easeOut(duration: 0.15)) { flash = (sign > 0, seconds, id) }
        model.jump(sign * Prefs.jump)
        Task {
            try? await Task.sleep(nanoseconds: 750_000_000)
            if flash?.id == id { withAnimation(.easeOut(duration: 0.25)) { flash = nil } }
        }
    }

    private func drag(_ from: CGPoint, _ by: CGPoint, _ first: Bool, _ size: CGSize) {
        guard !fast else { return }
        if first {
            if abs(by.x) > abs(by.y) {
                guard model.length > 0 else { return }
                hand = Hand(kind: .seek, from: model.clock.time, now: model.clock.time)
            } else if from.x < size.width / 2 {
                if light == nil { light = UIScreen.main.brightness }
                hand = Hand(kind: .light, from: Double(UIScreen.main.brightness), now: Double(UIScreen.main.brightness))
            } else {
                hand = Hand(kind: .volume, from: Double(VolumeKnob.level), now: Double(VolumeKnob.level))
            }
            Haptics.tick()
        }
        guard var h = hand else { return }
        switch h.kind {
        case .seek:
            // The whole width is a few minutes, whatever the length.
            h.now = min(model.length, max(0, h.from + by.x / size.width * min(300, max(90, model.length / 8))))
        case .light:
            h.now = min(1, max(0, h.from - by.y / (size.height * 0.8)))
            UIScreen.main.brightness = h.now
        case .volume:
            h.now = min(1, max(0, h.from - by.y / (size.height * 0.8)))
            VolumeKnob.level = Float(h.now)
        }
        hand = h
    }

    /// What the finger is doing, in the middle or at the top.
    @ViewBuilder private var feedback: some View {
        ZStack {
            if let h = hand {
                switch h.kind {
                case .seek:
                    VStack(spacing: 4) {
                        Text(clockText(h.now)).font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                        Text((h.now >= h.from ? "+" : "−") + clockText(abs(h.now - h.from))).font(.headline).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
                    .plateKey(RoundedRectangle(cornerRadius: 24, style: .continuous))
                case .light: meter(h.now < 0.34 ? "sun.min.fill" : "sun.max.fill", h.now)
                case .volume: meter(h.now <= 0.001 ? "speaker.slash.fill" : h.now < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill", h.now)
                }
            }
            if let f = flash {
                HStack {
                    if f.forward { Spacer() }
                    VStack(spacing: 6) {
                        Image(systemName: f.forward ? "forward.fill" : "backward.fill").font(.system(size: 26, weight: .bold))
                        Text("\(Int(f.seconds)) שנ׳").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 130, height: 130)
                    .background(Circle().fill(.white.opacity(0.16)))
                    .padding(.horizontal, 50)
                    if !f.forward { Spacer() }
                }
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
    }

    private func meter(_ symbol: String, _ v: Double) -> some View {
        VStack {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).frame(width: 24)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: g.size.width * v)
                    }
                }
                .frame(width: 130, height: 6)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(height: 44)
            .plateKey(Capsule())
            Spacer()
        }
        .padding(.top, 24)
    }

    private func remark(_ s: String) -> some View {
        VStack {
            Text(s).font(.subheadline.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 18).frame(height: 40).plateKey(Capsule())
            Spacer()
        }
        .padding(.top, 118)          // under the keys, not on them
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // MARK: keys

    /// The page lies under the notch and the corners, so the window is asked where they are.
    private static var edges: UIEdgeInsets {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }?.safeAreaInsets ?? .zero
    }

    private func keys(_ size: CGSize, _ edges: UIEdgeInsets) -> some View {
        let wide = size.width > size.height, side = max(20, max(edges.left, edges.right) + (wide ? 12 : 0))
        return ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.65), location: 0), .init(color: .black.opacity(0.22), location: 0.17), .init(color: .clear, location: 0.36), .init(color: .clear, location: 0.58),
                                   .init(color: .black.opacity(0.3), location: 0.78), .init(color: .black.opacity(0.72), location: 1)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false).fades()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    key("xmark", "סגירה") { leave() }
                    // Two lines here, and two on the other side: the film, and what it is made of.
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.title).font(.system(size: 19, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                        HStack(spacing: 8) {
                            if let s = model.subtitle { Text(s).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).layoutPriority(-1) }
                            if model.stage == .on, let f = model.source?.facts { Badges(facts: f).transition(.opacity) }
                        }
                        .frame(height: 17, alignment: .leading)        // the place is kept, so nothing moves when they come
                        .animation(.easeInOut(duration: 0.4), value: model.stage == .on ? model.source?.id : nil)
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 4).fades()
                    Spacer(minLength: 8)
                    if wide { Ending(clock: model.clock, length: model.stage == .on ? model.length : 0, rate: model.rate).padding(.trailing, 6).fades() }
                    if model.stage == .on {
                        HStack(spacing: 0) {
                            bare("airplayvideo", "העברה למכשיר אחר") { sheet = .devices }
                            bare(model.filled ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", "גודל התמונה") { model.filled.toggle() }
                            if model.engine?.floats == true { bare("pip.enter", "חלון צף") { model.float() } }
                        }
                        .padding(.horizontal, 5).plateKey(Capsule())
                    }
                }
                .padding(.top, wide ? 22 : edges.top + 6)
                Spacer()
                if model.stage == .on {
                    VStack(spacing: wide ? 6 : 14) {
                        SeekBar(clock: model.clock, glimpse: model.glimpse, length: model.length, short: model.health == 0, seek: { model.seek($0) }, peek: { model.peek($0) }, touched: { hiding?.cancel() }, left: rest)
                            .opacity(wide && menu != nil && menu != .devices ? 0 : 1).animation(.easeOut(duration: 0.2), value: menu).fades()       // not behind a menu
                        if wide {
                            ZStack {
                                HStack(spacing: 10) { lists; Spacer(); tracks }
                                transport
                            }
                        } else {
                            transport
                            HStack(spacing: 10) { lists; Spacer(); tracks }
                        }
                    }
                    .padding(.bottom, wide ? 16 : edges.bottom + 8)
                }
            }
            .padding(.horizontal, side)
            // Out of the way of the picture, each under a thumb.
            if model.stage == .on {
                HStack {
                    faint("lock", "נעילת המסך") {
                        locked = true
                        model.say("המסך נעול")
                        rest()
                    }
                    Spacer()
                    if !Pad.on { faint("rotate.right", "סיבוב המסך") { turnTo(!wide) } }
                }
                .padding(.horizontal, side)
                .environment(\.keysOn, keysOn && menu == nil)           // nothing peeps out from behind a menu
                .allowsHitTesting(menu == nil)
                .animation(.easeOut(duration: 0.2), value: menu)
            }
        }
    }

    /// Under the picture and not on it.
    private var transport: some View {
        HStack(spacing: 18) {
            small("gobackward.\(Int(Prefs.jump))", "אחורה") { model.jump(-Prefs.jump) }
            Image(systemName: model.paused ? "play.fill" : "pause.fill").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 84, height: 56).plateKey(Capsule())
                .press(model.paused ? "נגן" : "עצור") { rest(); model.toggle() }
            small("goforward.\(Int(Prefs.jump))", "קדימה") { model.jump(Prefs.jump) }
        }
    }
    @ViewBuilder private var lists: some View {
        // As large as the pair on the other side.
        HStack(spacing: 7) {
            Image(systemName: "list.bullet.rectangle").font(.system(size: 16, weight: .semibold))
            Text("מקורות").font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize()
        }
        .environment(\.layoutDirection, .rightToLeft)
        .foregroundStyle(.white).frame(width: 102, height: 44).plateKey(Capsule())
        .press("מקורות") { hiding?.cancel(); sheet = .sources }
        if model.isTV {
            Text("פרקים").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 44).plateKey(Capsule())
                .press("כל הפרקים") { hiding?.cancel(); sheet = .episodes }
        }
        if let n = model.next { key("forward.end.fill", "הפרק הבא") { model.go(n) } }
    }
    private var tracks: some View {
        HStack(spacing: 0) {
            bare("waveform", "קול") { sheet = .sound }
            bare("captions.bubble", "כתוביות") { sheet = .words }
        }
        .padding(.horizontal, 5).plateKey(Capsule())
    }
    private func bare(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).frame(width: 46, height: 44).contentShape(Rectangle())
            .press(name) { rest(); action() }
    }

    private func key(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).frame(width: 44, height: 44).plateKey(Circle())
            .press(name) { rest(); action() }
    }

    /// Beside the picture and not under it: smaller and clearer than the rest, but as easy to hit.
    private func faint(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.8)).frame(width: 36, height: 36)
            .plateKey(Circle())
            .frame(width: 48, height: 48).contentShape(Rectangle())
            .press(name) { rest(); action() }
    }

    private func small(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Image(systemName: symbol).font(.system(size: 21, weight: .semibold)).foregroundStyle(.white).frame(width: 50, height: 50).plateKey(Circle())
            .press(name) { rest(); action() }
    }

    /// Double speed that stays without a finger. A tap gives back the one from before.
    private var lockedSpeed: some View {
        VStack {
            HStack(spacing: 6) {
                Text("×2").font(.system(size: 15, weight: .bold, design: .rounded))
                Image(systemName: "lock.fill").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 34).plateKey(Capsule())
            .padding(5).contentShape(Rectangle())
            .press("מהירות כפולה נעולה. לחיצה מחזירה למהירות הקודמת") {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { fastLocked = false }
                model.rate = before
                rest()
            }
            Spacer()
        }
        .padding(.top, 70)
    }

    private var unlock: some View {
        VStack {
            Spacer()
            Label("פתיחת הנעילה", systemImage: "lock.open.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 22).frame(height: 50).plateKey(Capsule())
                .press("פתיחת הנעילה") {
                    withAnimation { locked = false }
                    rest()
                }
        }
        .padding(.bottom, 36)
    }
}

/// Double speed under a finger: how fast it runs, above the finger, and beside it the way down to a lock that keeps it so.
private struct FastTrack: View {
    let press: PlayerPage.LongPress
    let rate: Double
    private let dots = 6
    var body: some View {
        GeometryReader { g in
            // Beside the finger, toward the middle, so the hand never lies on it.
            let x = min(g.size.width - 34, max(34, press.at.x + (press.at.x > g.size.width / 2 ? -58 : 58)))
            let long: CGFloat = 126, up = press.freeing, top = up ? max(press.at.y - 14, long + 44) : min(press.at.y + 14, g.size.height - long - 44), way: CGFloat = up ? -1 : 1
            let quiet = press.shut || press.calm
            ZStack {
                Text("×\(rate.formatted())").font(.system(size: 21, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .padding(.horizontal, 20).frame(height: 46).bubble(Capsule())
                    .position(x: min(g.size.width - 60, max(60, press.at.x)), y: max(44, press.at.y - 86))
                TimelineView(.animation(paused: press.shut)) { time in
                    let t = time.date.timeIntervalSinceReferenceDate
                    ZStack {
                        ForEach(0..<dots, id: \.self) { i in
                            let place = CGFloat(i) / CGFloat(dots), passed = press.pull >= place + 0.08
                            // A soft light that runs down, again and again.
                            let run = (t / 1.5).truncatingRemainder(dividingBy: 1) * Double(dots + 3) - 1, near = max(0, 1 - abs(run - Double(i)) / 1.6)
                            Circle().fill(.white.opacity(passed ? 1 : 0.24 + 0.5 * near))
                                .frame(width: 6, height: 6)
                                .scaleEffect(passed ? 1.2 : 1 + 0.25 * near)
                                .shadow(color: .black.opacity(0.45), radius: 2)
                                .position(x: x, y: top + way * place * (long - 26))
                        }
                    }
                }
                .opacity(quiet ? 0 : 1)
                // What the finger pulls, wherever the finger itself is: a drop of light with its trail, down to the lock.
                Capsule().fill(LinearGradient(colors: [.white.opacity(0.05), .white.opacity(0.85)], startPoint: up ? .bottom : .top, endPoint: up ? .top : .bottom))
                    .frame(width: 6, height: max(6, press.pull * long))
                    .position(x: x, y: top + way * press.pull * long / 2)
                    .opacity(quiet ? 0 : 1)
                Circle().fill(.white).frame(width: 20, height: 20).shadow(color: .white.opacity(0.7), radius: 7)
                    .scaleEffect(press.shut ? 0.2 : 1 + 0.15 * press.pull)
                    .position(x: x, y: top + way * press.pull * long)
                    .opacity(quiet ? 0 : 1)
                Image(systemName: press.shut != up ? "lock.fill" : "lock.open.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44).bubble(Circle())
                    .scaleEffect(press.shut ? 1.32 : 0.82 + 0.38 * press.pull)
                    .position(x: x, y: top + way * long)
                    .opacity(press.calm ? 0 : 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The words of the add-ons' subtitles, over the picture.
private struct Words: View {
    @ObservedObject var clock: PlayerClock
    let style: SubtitleStyle
    let screen: CGSize
    let lifted: Bool            // above the keys while they are shown
    let strip: Bool             // above the episodes
    var tight = false
    let over: Bool              // a menu is open below: onto the film itself
    var sample = false          // how they look is being chosen: there is always something to see
    /// On a phone that stands the film is a band in the middle, and the words belong right under it, not far below.
    private var base: Double {
        let tall = screen.height > screen.width * 1.3
        return tall ? max(0, (screen.height - screen.width * 9 / 16) / 2 - 96 + screen.height * (style.height - 0.06)) : screen.height * style.height
    }
    var body: some View {
        VStack {
            Spacer()
            SubtitleText(text: clock.words.isEmpty && sample ? "ככה ייראו הכתוביות" : clock.words, style: style, screen: screen, tight: tight)
        }
        .overlay(alignment: .top) { SubtitleText(text: clock.above, style: style, screen: screen, tight: tight).padding(.top, screen.height > screen.width * 1.3 ? max(0, (screen.height - screen.width * 9 / 16) / 2 + 6) : screen.height * 0.05) }
        .frame(maxWidth: .infinity)
        .padding(.bottom, over ? (screen.height - screen.width * 9 / 16) / 2 + 10 : max(base, strip ? Pad.size(252) : lifted ? (screen.width > screen.height ? 128 : 220) : 0))
        .animation(.spring(response: 0.42, dampingFraction: 0.9), value: lifted)
        .animation(.easeInOut(duration: 0.32), value: over)
        .animation(.easeOut(duration: 0.3), value: strip)
        .allowsHitTesting(false)
    }
}

/// It stopped to load: how much of what it waits for is here.
private struct Filling: View {
    @ObservedObject var clock: PlayerClock
    let net: PlayerModel.Net
    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.large).tint(.white)
            if clock.filled > 0 && clock.filled < 100 { Text("\(clock.filled)%").font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white).shadow(color: .black, radius: 4) }
            // What is wrong, instead of a circle that turns with no reason.
            if net != .fine {
                HStack(spacing: 8) {
                    Image(systemName: net == .gone ? "wifi.slash" : "wifi.exclamationmark")
                    Text(net == .gone ? "אין אינטרנט. ממשיך לבד כשהוא יחזור" : "האינטרנט חלש, אוסף קצת קדימה")
                }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 38).plateKey(Capsule())
                .environment(\.layoutDirection, .rightToLeft)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The lighter part is what is already here. It grows softly, and turns gold when there may soon be nothing left to play; no numbers run.
private struct SeekBar: View {
    @ObservedObject var clock: PlayerClock
    @ObservedObject var glimpse: Glimpse
    let length: Double
    let short: Bool
    let seek: (Double) -> Void
    let peek: (Double) -> Void
    let touched: () -> Void
    let left: () -> Void
    @State private var held: Double?
    @State private var step = 0
    @State private var gain = 1.0

    private static let names = ["למעלה לדיוק", "חצי מהירות", "רבע מהירות", "מדויק"]
    /// How far above the bar each finer step begins.
    private static let starts: [CGFloat] = [36, 92, 148]

    var body: some View {
        let now = held ?? clock.time
        HStack(spacing: 12) {
            Text(clockText(now)).frame(minWidth: 46, alignment: .leading)
            GeometryReader { g in
                let w = g.size.width, part = length > 0 ? min(1, max(0, now / length)) : 0, ready = length > 0 ? min(1, max(0, clock.buffered / length)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(short ? Color(red: 1, green: 0.74, blue: 0.25).opacity(0.85) : .white.opacity(0.36)).frame(width: w * ready)
                        .animation(.easeInOut(duration: 1.2), value: ready)
                        .animation(.easeInOut(duration: 1.8), value: short)
                    Capsule().fill(.white).frame(width: w * part)
                    let dot: CGFloat = held == nil ? 13 : 20
                    Circle().fill(.white).frame(width: dot, height: dot).shadow(color: .black.opacity(0.45), radius: 3)
                        .frame(height: 0).offset(x: min(w - dot, max(0, w * part - dot / 2)))
                }
                .frame(height: held == nil ? 4 : 10)
                .frame(maxHeight: .infinity)
                .animation(.spring(response: 0.3, dampingFraction: 0.75), value: held == nil)
                .allowsHitTesting(false)
                .overlay { ScrubPad(tell: touch) }
                .overlay(alignment: .bottomLeading) {
                    if held != nil { bubble(now).fixedSize().frame(width: Pad.size(216)).offset(x: min(max(-30, w * part - Pad.size(108)), w - Pad.size(216) + 30), y: -40).transition(.opacity).allowsHitTesting(false) }
                }
            }
            .frame(height: 34)
            Text("−" + clockText(length - now)).frame(minWidth: 52, alignment: .trailing)
        }
        .font(.system(size: 13, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("מיקום בסרט")
        .accessibilityValue(clockText(clock.time))
        .accessibilityAdjustableAction { seek(clock.time + ($0 == .increment ? 30 : -30)) }
    }

    /// The moment itself, small, over the finger.
    private func bubble(_ at: Double) -> some View {
        VStack(spacing: 6) {
            // Its size is given in full: the bar it stands on is only 34 high and would squeeze it to nothing.
            let s = Self.fitted(glimpse.image?.size)
            ZStack {
                Color(white: 0.1)
                if let i = glimpse.image { Image(uiImage: i).resizable() }
                if glimpse.looking { ProgressView().tint(.white).opacity(glimpse.image == nil ? 1 : 0.7) }
            }
            .frame(width: s.width, height: s.height)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.6), radius: 10, y: 4)
            VStack(spacing: 0) {
                Text(clockText(at)).font(.system(size: 22, weight: .bold, design: .rounded))
                Text(Self.names[step]).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            }
            .shadow(color: .black, radius: 4)
        }
    }

    private static func fitted(_ s: CGSize?) -> CGSize {
        let most = CGSize(width: Pad.size(216), height: Pad.size(122))
        guard let s, s.width > 0, s.height > 0 else { return most }
        let k = min(most.width / s.width, most.height / s.height)
        return CGSize(width: s.width * k, height: s.height * k)
    }

    private func touch(_ m: ScrubPad.Move) {
        guard length > 0 else { return }
        switch m {
        case .began:
            touched()
            Haptics.tick()
            step = 0
            gain = 1
            withAnimation(.easeOut(duration: 0.15)) { held = clock.time }
            peek(clock.time)
        case .tapped(let p):
            held = nil
            glimpse.rest()
            seek(p * length)
            left()
        case .moved(let across, let above, let width):
            // The lines between the steps give a little on the way back, so they don't flicker.
            var s = 0
            for (i, start) in Self.starts.enumerated() where above > start - (step > i ? 10 : 0) { s = i + 1 }
            if s != step { step = s; Buzz.shared.play(.notch(0.9)) }
            let perPoint = length / Double(width)
            // The finest step is about a second per point, however long the film is.
            let wanted = [1, 0.5, 0.25, min(0.12, 0.8 / max(0.1, perPoint))][step]
            gain += (wanted - gain) * 0.5
            let was = held ?? clock.time, to = min(length - 1, max(0, was + Double(across) * perPoint * gain))
            let notch: Double = step == 3 ? 10 : step == 0 ? 300 : 60
            if Int(to / notch) != Int(was / notch) { Buzz.shared.play(.notch(0.15)) }
            held = to
            peek(to)
        case .left(let done):
            if done, let h = held { seek(h) }
            withAnimation(.easeOut(duration: 0.2)) { held = nil }
            glimpse.rest()
            left()
        }
    }
}

/// Before the picture: the title, and what is happening.
private struct KeysOnKey: EnvironmentKey { static let defaultValue = true }
private extension EnvironmentValues {
    /// The keys of the page are shown. Real glass can't be faded from outside: there it only vanishes at the end. So every key turns its own into nothing.
    var keysOn: Bool {
        get { self[KeysOnKey.self] }
        set { self[KeysOnKey.self] = newValue }
    }
}
/// The milky glass of Apple's own player: what is behind it melts and shines through, with no dark plate under it.
private struct GlassKey<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.keysOn) private var on
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(on ? .regular : .identity, in: shape)
        } else {
            content.background { shape.fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
                .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.6).allowsHitTesting(false))
        }
    }
}
private struct FadeOut: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { if #available(iOS 26.0, *) { content } else { content.opacity(on ? 1 : 0) } }
}
/// What is on the glass, and whatever has none, fades by itself.
private struct Fades: ViewModifier {
    @Environment(\.keysOn) private var on
    func body(content: Content) -> some View { if #available(iOS 26.0, *) { content.opacity(on ? 1 : 0) } else { content } }
}
private extension View {
    func plateKey<S: InsettableShape>(_ shape: S) -> some View { modifier(Fades()).modifier(GlassKey(shape: shape)) }
    func fades() -> some View { modifier(Fades()) }
    /// A drop of Liquid Glass, for what comes for a moment under a finger.
    @ViewBuilder func bubble<S: InsettableShape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) { self.glassEffect(.regular, in: shape) } else { self.plateKey(shape) }
    }
    /// Liquid Glass, a little dark so that white words are read over a bright scene.
    @ViewBuilder func glassCard(_ corner: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        if #available(iOS 26.0, *) {
            self.clipShape(shape).glassEffect(.regular.tint(.black.opacity(0.42)), in: shape)
        } else {
            self.background(Color(white: 0.08).opacity(0.5)).background(.ultraThinMaterial).clipShape(shape)
                .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.7).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.4), radius: 24)
        }
    }
}

// MARK: - panels

/// The episodes along the bottom, each with a picture out of it, while the film goes on above them.
private struct EpisodeStrip: View {
    @ObservedObject var model: PlayerModel
    let side: CGFloat
    let close: () -> Void
    @State private var season = 0
    @State private var list: [Episode]?
    @State private var failed = false

    private let wide = Pad.size(196)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(model.seasons, id: \.self) { s in
                                Text("עונה \(s)").font(.system(size: 15, weight: .semibold)).foregroundStyle(s == season ? .black : .white)
                                    .padding(.horizontal, 16).frame(height: 38)
                                    .background { if s == season { Capsule().fill(.white) } }
                                    .plateKey(Capsule())
                                    .press("עונה \(s)") { withAnimation(.easeOut(duration: 0.2)) { season = s } }
                                    .id(s)
                            }
                        }
                        .padding(.leading, side)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: season) { _, s in withAnimation { proxy.scrollTo(s, anchor: .center) } }
                }
                Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white).frame(width: 38, height: 38).plateKey(Circle())
                    .press("סגירה", close)
                    .padding(.trailing, side)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        if let list { ForEach(list) { card($0).id($0.id) } }
                        else if failed { Text("לא הצלחתי להביא את הפרקים").foregroundStyle(.white.opacity(0.7)).frame(height: wide * 9 / 16) }
                        else { ForEach(0..<5, id: \.self) { _ in Shimmer(corner: 14).frame(width: wide, height: wide * 9 / 16) } }
                    }
                    .padding(.horizontal, side)
                }
                .scrollIndicators(.hidden)
                .frame(height: wide * 9 / 16 + 74)
                .onChange(of: list) { _, l in
                    guard l != nil, let e = model.episode, e.season == season else { return }
                    DispatchQueue.main.async { proxy.scrollTo(e.id, anchor: .center) }
                }
            }
        }
        .onAppear { season = model.episode?.season ?? model.seasons.first ?? 1 }
        .task(id: season) {
            guard season > 0, let show = model.match.tmdb else { return }
            list = nil
            failed = false
            let l = await Episodes.load(show: show, season: season)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { list = l; failed = l == nil }
        }
    }

    private func card(_ e: Episode) -> some View {
        let here = e.id == model.episode?.id
        return Button {
            Haptics.click()
            close()
            if !here { model.go(e) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Color(white: 0.16)
                    .frame(width: wide, height: wide * 9 / 16)
                    .overlay { if e.still != nil { Poster(url: e.still, points: wide) } else { OwnStill(match: model.match, episode: e, numbered: false) } }
                    .overlay(alignment: .bottom) { LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom).frame(height: 54) }
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 6) {
                            Image(systemName: here ? "waveform" : "play.fill").font(.system(size: 10, weight: .bold))
                            Text(["פרק \(e.number)", e.minutes.flatMap { $0 > 0 ? "\($0) דק׳" : nil }].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white).padding(10)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(here ? 1 : 0.16), lineWidth: here ? 2.5 : 0.7))
                Text(e.name ?? "פרק \(e.number)").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(e.aired ? e.story ?? e.shortDate ?? "" : e.shortDate.map { "ישודר ב-\($0)" } ?? "עוד לא שודר").font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(2).multilineTextAlignment(.leading)
            }
            .frame(width: wide, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(TileStyle())
        .disabled(!e.aired)
        .opacity(e.aired ? 1 : 0.45)
        .accessibilityLabel("\(e.label) \(e.name ?? "")")
    }
}

// MARK: the small menus

/// As tall as what is in it, and it scrolls only when there is no room.
private struct MenuBox<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { MenuList { content() }.padding(.vertical, 10).glassCard(26) }
}

/// As high as what is in it. Only what is too long is scrolled, and then it melts away at the ends and isn't cut.
private struct MenuList<Content: View>: View {
    var to: String?             // where to begin
    @ViewBuilder let content: () -> Content
    var body: some View {
        ViewThatFits(in: .vertical) {
            rows
            ScrollViewReader { p in
                ScrollView { rows.padding(.bottom, 10) }.scrollIndicators(.hidden)
                    .mask(LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .black, location: 0.04), .init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                    .onAppear { if let to { p.scrollTo(to, anchor: .center) } }
            }
        }
    }
    private var rows: some View { VStack(alignment: .leading, spacing: 0) { content() }.frame(maxWidth: .infinity, alignment: .leading) }
}

private struct MenuTitle: View {
    let text: String
    var back: (() -> Void)?
    var body: some View {
        HStack(spacing: 8) {
            if back != nil { Image(systemName: "chevron.backward").font(.system(size: 13, weight: .bold)) }
            Text(text).font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white.opacity(back == nil ? 0.65 : 0.9))
        .padding(.horizontal, 20).frame(height: 36).contentShape(Rectangle())
        .onTapGesture { if let back { Haptics.tick(); back() } }
        .accessibilityAddTraits(back == nil ? .isHeader : .isButton)
    }
}

private struct MenuRow: View {
    let name: String
    var more: String?
    var on = false
    var opens = false
    var tag: String?
    let action: () -> Void
    var body: some View {
        Button { Haptics.tick(); action() } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).opacity(on ? 1 : 0).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 7) {
                        Text(name).font(.system(size: 16, weight: .medium)).lineLimit(1)
                        if let tag { Text(tag).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 7).frame(height: 17).background(Capsule().fill(.white.opacity(0.16))) }
                    }
                    if let more, !more.isEmpty { Text(more).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if opens { Image(systemName: "chevron.forward").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.6)) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: more?.isEmpty == false ? 50 : 42)
            // The one in use stands on a quiet light.
            .background { if on { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.white.opacity(0.1)).padding(.horizontal, 8) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(TileStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
private struct MenuLine: View { var body: some View { Rectangle().fill(.white.opacity(0.14)).frame(height: 0.7).padding(.horizontal, 20).padding(.vertical, 6) } }

/// Where the film goes on: the same key and the same small card as Apple's own.
private struct DevicesMenu: View {
    @ObservedObject var model: PlayerModel
    let gone: () -> Void
    @ObservedObject private var link = TVLink.shared
    @State private var busy: String?
    @State private var trouble: String?

    var body: some View {
        MenuBox {
            MenuTitle(text: "איפה לצפות")
            row(Device.mine.icon, Pad.on ? "האייפד הזה" : "האייפון הזה", nil, on: true, busy: false) {}
            // Without a TV that is known here, the remote still knows one.
            if !link.paired { row("tv", "הטלוויזיה", "דרך אפליקציית השלט", on: false, busy: busy == "remote") { send(nil) } }
            ForEach(link.others) { d in row(d.icon, d.title, d.detail, on: false, busy: busy == d.id) { send(d) } }
            if let trouble { Text(trouble).font(.system(size: 13)).foregroundStyle(.orange).padding(.horizontal, 20).padding(.vertical, 8).fixedSize(horizontal: false, vertical: true) }
            else if !link.others.contains(where: { $0.kind != .tv }) {
                Text(Pad.on ? "אייפון מופיע כאן כשפופקורן פתוח בו, אחרי חיבור אחד בהגדרות." : "אייפד מופיע כאן כשפופקורן פתוח בו, אחרי חיבור אחד בהגדרות.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45)).padding(.horizontal, 20).padding(.vertical, 8).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ icon: String, _ name: String, _ more: String?, on: Bool, busy: Bool, _ action: @escaping () -> Void) -> some View {
        Button { Haptics.tick(); action() } label: {
            HStack(spacing: 13) {
                Image(systemName: icon).font(.system(size: 19)).frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 16, weight: .medium)).lineLimit(1)
                    if let more { Text(more).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if busy { ProgressView().tint(.white) } else if on { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)) }
            }
            .foregroundStyle(.white).padding(.horizontal, 18).frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(TileStyle())
        .disabled(self.busy != nil)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func send(_ d: Device?) {
        busy = d?.id ?? "remote"
        trouble = nil
        let done: (Bool) -> Void = { ok in
            busy = nil
            if ok { gone() } else { trouble = "לא עבר לטלוויזיה. צריך שפופקורן יהיה פתוח בה, או את אפליקציית השלט באייפון." }
        }
        guard let d, d.kind != .tv else {
            return Handoff.shared.toTV(model.match, episode: model.episode, at: model.clock.time + (model.mix?.later ?? 0), source: model.mix?.voice ?? model.source, words: model.picked, delay: model.delay, done: done)
        }
        Task {
            do {
                try await TVLink.shared.play(model.match, episode: model.episode, at: model.clock.time + (model.mix?.later ?? 0), source: model.mix?.voice ?? model.source, on: d)
                Haptics.strong()
                done(true)
            } catch { busy = nil; trouble = error.localizedDescription }
        }
    }
}

private struct SoundMenu: View {
    @ObservedObject var model: PlayerModel
    var body: some View {
        MenuBox {
            MenuTitle(text: "שמע")
            let voices = model.voices
            if voices.isEmpty { Text("אין מידע על פסי הקול").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).padding(20) }
            ForEach(voices) { v in MenuRow(name: v.name, more: v.more, on: v.on) { if !v.on { v.pick() } } }
            if model.mayBeForeign {
                MenuLine()
                MenuRow(name: "שומעים שפה אחרת?", more: "מעבר למקור אחר, וזה לא ייבחר שוב לבד") { model.heardForeign() }
            }
        }
    }
}

/// What the picture and the sound are, in small white frames. As many as there is room for, the most important first.
struct Badges: View {
    let facts: Source.Facts
    private var all: [String] {
        [facts.lines == 0 ? nil : facts.lines == 2160 ? "4K" : "\(facts.lines)p", facts.enhanced ? "IMAX Enhanced" : facts.imax ? "IMAX" : nil, facts.hdr, facts.sound].compactMap { $0 }
    }
    /// The signs that the owner put in. Whatever has none is written.
    private static let signs = ["IMAX": "imax", "IMAX Enhanced": "imaxplus", "Dolby Vision": "vision", "HDR10+": "hdr10plus", "Atmos": "atmos", "TrueHD": "truehd", "DD+": "ddplus", "DTS": "dts", "DTS-HD MA": "dtshd"]
    var body: some View {
        let l = all
        if !l.isEmpty {
            ViewThatFits(in: .horizontal) {
                row(l)
                if l.count > 3 { row(Array(l.prefix(3))) }
                if l.count > 2 { row(Array(l.prefix(2))) }
                row(Array(l.prefix(1)))
            }
        }
    }
    private func row(_ l: [String]) -> some View {
        HStack(spacing: 10) {
            ForEach(l, id: \.self) { s in
                if let f = Self.signs[s], let i = UIImage(named: "logo-" + f) {
                    let high: CGFloat = f == "imax" ? 9.8 : f == "atmos" || f == "hdr10plus" ? 11.5 : 16         // one line, or two: the letters come out alike
                    Image(uiImage: i).renderingMode(.template).resizable().scaledToFit().frame(height: high).foregroundStyle(.white.opacity(0.92)).accessibilityLabel(s)
                } else {
                Text(s.uppercased()).font(.system(size: 9.5, weight: .bold)).kerning(0.3).foregroundStyle(.white.opacity(0.9)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 5).frame(height: 16)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.4), lineWidth: 0.7))
                }
            }
        }
    }
}

/// The time now, and when the film will be over: it moves with every jump and with the speed.
private struct Ending: View {
    @ObservedObject var clock: PlayerClock
    let length: Double, rate: Double
    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { c in
            VStack(alignment: .trailing, spacing: 3) {
                Text(c.date, format: .dateTime.hour().minute()).font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(.white)
                if length > 0 {
                    HStack(spacing: 4) {
                        Text(Date().addingTimeInterval(max(0, length - clock.time) / max(0.25, rate)), format: .dateTime.hour().minute())
                        Text("סיום ב־")
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .monospacedDigit().lineLimit(1).fixedSize()
        }
        .shadow(color: .black.opacity(0.5), radius: 4)
    }
}

/// On or off, and three small pages: which words, their timing, and how they look. All in the same place, never a page of its own.
private struct WordsMenu: View {
    enum Page { case main, timing, lines, look }
    @ObservedObject var model: PlayerModel
    @State private var page = Page.main
    @State private var makers = false            // the small card with who translates

    var body: some View {
        VStack(spacing: 0) {
            // It stays while the list under it moves.
            switch page {
            case .main: head
            case .timing: MenuTitle(text: "סנכרון") { open(.main) }
            case .lines: MenuTitle(text: "מה אומרים עכשיו?") { open(.timing) }
            case .look: MenuTitle(text: "עיצוב כתוביות") { open(.main) }
            }
            switch page {
            case .main: MenuList(to: model.picked?.id) { main }
            case .timing: MenuList { timing }
            case .lines: MenuList { lines }
            case .look: MenuList { look }
            }
        }
        .padding(.top, 10).padding(.bottom, 8)
        .frame(minHeight: makers ? 250 : nil, alignment: .top)
        .opacity(makers ? 0.35 : 1)
        .allowsHitTesting(!makers)
        .overlay {
            if makers {
                ZStack {
                    Color.black.opacity(0.001).onTapGesture { shut() }.accessibilityHidden(true)
                    MakerMenu(model: model, close: shut).padding(.horizontal, 14).transition(.scale(scale: 0.85, anchor: .top).combined(with: .opacity))
                }
            }
        }
        .glassCard(26)
        .animation(.easeOut(duration: 0.18), value: page)
        .onChange(of: page) { _, p in model.styling = p == .look }
        .onDisappear { model.styling = false }
    }
    private func open(_ p: Page) { page = p }
    private func shut() { withAnimation(.easeOut(duration: 0.18)) { makers = false } }

    private var head: some View {
        HStack(spacing: 7) {
            Text("כתוביות").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            small("סנכרון") { open(.timing) }
            small("עיצוב") { open(.look) }
        }
        .padding(.leading, 20).padding(.trailing, 14).frame(height: 40)
    }
    private func small(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button { Haptics.tick(); action() } label: {
            Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.9)).padding(.horizontal, 12).frame(height: 28)
                .background(Capsule().fill(.white.opacity(0.1))).overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.6)).contentShape(Capsule())
        }
        .buttonStyle(TileStyle())
    }

    private func about(_ t: Track) -> String {
        "מובנות בסרט" + (t.partial ? " · קטעים בלבד" : t.name.range(of: "sdh|hearing", options: [.regularExpression, .caseInsensitive]) != nil ? " · לכבדי שמיעה" : "")
    }
    @ViewBuilder private var main: some View {
        let all = model.offered, on = model.picked != nil || model.tracks.contains { $0.kind == .subtitle && $0.on }
        let before = all.inside.count, count = before + all.outer.count, name = Language.name(all.language), whole = all.inside.contains { !$0.partial }
        MenuRow(name: "ללא כתוביות", on: !on) { model.pick(nil as OuterSubtitle?) }
        // Right after "none", always, and not one of the numbered ones.
        if model.showsSmart { SmartRow(model: model) { withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) { makers = true } } }
        ForEach(Array(all.inside.enumerated()), id: \.element.id) { i, t in
            MenuRow(name: count == 1 ? name : "\(name) \(i + 1)", more: about(t), on: t.on && model.picked == nil, tag: i == 0 && whole ? "מומלץ" : nil) { model.pick(t) }
        }
        ForEach(Array(all.outer.enumerated()), id: \.element.id) { i, s in
            MenuRow(name: count == 1 ? name : "\(name) \(before + i + 1)", more: [s.addon, WordsFit.made(s.release ?? s.name)].compactMap { $0 }.joined(separator: " · "),
                    on: model.picked == s, tag: s.id == model.advised && !whole ? "מומלץ" : nil) { model.pick(s) }
        }
        if !model.vetted, count < 12 {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small).tint(.white)
                Text(count == 0 ? "מחפש כתוביות…" : "בודק עוד…").font(.system(size: 13)).foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 20).frame(height: 40)
        } else if count == 0 {
            Text("לא נמצאו כתוביות זמינות").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).padding(.horizontal, 20).frame(height: 44)
        }
    }

    @ViewBuilder private var timing: some View {
        HStack(spacing: 6) {
            shift(-0.5)
            shift(-0.1)
            VStack(spacing: 0) {
                Text(model.delay == 0 ? "0" : (model.delay > 0 ? "+" : "−") + String(format: "%.1f", abs(model.delay))).font(.system(size: 19, weight: .bold, design: .rounded)).monospacedDigit()
                Text(model.delay == 0 ? "שניות" : model.delay > 0 ? "מאוחר יותר" : "מוקדם יותר").font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity)
            shift(0.1)
            shift(0.5)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 6)
        MenuLine()
        MenuRow(name: "סנכרון אוטומטי", more: said, on: { if case .done = model.fitting { return true } else { return false } }()) { model.fit(asked: true) }
            .disabled(model.picked == nil || model.fitting == .working)
            .opacity(model.picked == nil ? 0.5 : 1)
        if model.canChoose { MenuRow(name: "לפי מה שאומרים עכשיו", opens: true) { open(.lines) } }
        if model.delay != 0 { MenuRow(name: "איפוס") { model.shift(0) } }
    }
    private var said: String {
        switch model.fitting {
        case .working: return "משווה לסרטון…"
        case .done(let by): return abs(by) < 0.25 ? "כבר היו במקום" : "הוזזו ב-\(String(format: "%.1f", abs(by))) שניות"
        case .none(let why): return why
        case .idle: return model.picked == nil ? "הכתוביות שבתוך הסרטון כבר מסונכרנות" : "לפי הזמנים שבתוך הסרטון"
        }
    }
    private func shift(_ d: Double) -> some View {
        Button { Haptics.tick(); model.shift(model.delay + d) } label: {
            Text((d > 0 ? "+" : "−") + abs(d).formatted()).font(.system(size: 14, weight: .semibold, design: .rounded))
                .frame(width: 42, height: 38).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.14)))
        }
        .buttonStyle(TileStyle())
        .accessibilityLabel(d > 0 ? "לאחר ב-\(d.formatted()) שניות" : "להקדים ב-\(abs(d).formatted()) שניות")
    }

    /// The lines around this moment. The one that is heard is pressed, and the rest follow it.
    @ViewBuilder private var lines: some View {
        let t = model.clock.time - model.delay, near = model.around.filter { abs($0.from - t) < 40 }
        ForEach(Array(near.enumerated()), id: \.offset) { _, c in
            Button { Haptics.strong(); model.now(c); open(.timing) } label: {
                Text(c.text).font(.system(size: 14)).foregroundStyle(.white).multilineTextAlignment(.leading).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8).contentShape(Rectangle())
            }
            .buttonStyle(TileStyle())
        }
    }

    @ViewBuilder private var look: some View {
        VStack(alignment: .leading, spacing: 12) {
            line("גופן") { Chips(names: SubtitleStyle.faces.map(\.name), on: SubtitleStyle.faces.firstIndex { $0.id == model.style.letters } ?? 0) { model.style.face = SubtitleStyle.faces[$0].id } }
            line("משקל") { Chips(names: Array(SubtitleStyle.weights.prefix(model.style.weights)), on: model.style.strength) { model.style.weight = $0 } }
            line("צבע") { dots }
            Rectangle().fill(.white.opacity(0.1)).frame(height: 0.7)
            StyleBars(style: $model.style, window: false)
            Button { Haptics.tick(); withAnimation(.easeOut(duration: 0.2)) { model.style = SubtitleStyle() } } label: {
                Text("איפוס לברירת מחדל").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.75)).frame(maxWidth: .infinity).frame(height: 34)
                    .background(Capsule().fill(.white.opacity(0.08))).contentShape(Capsule())
            }
            .buttonStyle(TileStyle())
        }
        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 8)
    }
    private var dots: some View {
        HStack(spacing: 13) {
            ForEach(SubtitleStyle.colors.indices, id: \.self) { i in
                Button { Haptics.tick(); model.style.color = i } label: {
                    Circle().fill(SubtitleStyle.colors[i].color.opacity(0.9)).frame(width: 17, height: 17)
                        .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.2).padding(-3.5).opacity(model.style.color == i ? 1 : 0))
                        .padding(5).contentShape(Rectangle())
                }
                .buttonStyle(TileStyle())
                .accessibilityLabel(SubtitleStyle.colors[i].name)
            }
        }
    }
    private func line<V: View>(_ name: String, @ViewBuilder _ what: () -> V) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.65)).frame(width: 38, alignment: .leading)
            what()
            Spacer(minLength: 0)
        }
    }
}

/// One of a few, all in one row.
private struct Chips: View {
    let names: [String], on: Int
    let pick: (Int) -> Void
    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                Button { Haptics.tick(); pick(i) } label: {
                    Text(n).font(.system(size: 12.5, weight: i == on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.white.opacity(i == on ? 1 : 0.6))
                        .padding(.horizontal, 4).frame(maxWidth: .infinity).frame(height: 27)
                        .background(Capsule().fill(.white.opacity(i == on ? 0.2 : 0.06))).overlay(Capsule().strokeBorder(.white.opacity(i == on ? 0.45 : 0.08), lineWidth: 0.7)).contentShape(Capsule())
                }
                .buttonStyle(TileStyle())
                .accessibilityAddTraits(i == on ? .isSelected : [])
            }
        }
    }
}

private struct ClosePanelKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
private extension EnvironmentValues {
    /// Set where a panel stands beside the film and is not a sheet of its own.
    var closePanel: (() -> Void)? {
        get { self[ClosePanelKey.self] }
        set { self[ClosePanelKey.self] = newValue }
    }
}

private struct CloseKey: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closePanel) private var closePanel
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button { Haptics.tick(); if let closePanel { closePanel() } else { dismiss() } } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .bold)) }
                    .accessibilityLabel("סגירה")
            }
        }
        .modifier(SeeThrough())
    }
}
/// Beside the film the pages of a panel let its glass show.
private struct SeeThrough: ViewModifier {
    @Environment(\.closePanel) private var closePanel
    func body(content: Content) -> some View {
        if closePanel != nil { content.containerBackground(Color.clear, for: .navigation) } else { content }
    }
}
private extension View {
    func closeKey() -> some View { modifier(CloseKey()) }
}

private struct SourcesPanel: View {
    @ObservedObject var model: PlayerModel
    let done: () -> Void
    @State private var lines = 0                // 0: all
    @State private var addon = ""
    @State private var loaded = ""              // as it was when the list opened
    @ObservedObject private var rules = RuleBook.shared

    private var addons: [String] { model.sources.map(\.addon).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
    private var shown: [Source] { model.sources.filter { (lines == 0 || $0.facts.lines == lines) && (addon.isEmpty || $0.addon == addon) } }

    var body: some View {
        NavigationStack {
            List {
                // Part of the list, so nothing passes under it.
                VStack(spacing: 8) {
                    Picker("איכות", selection: $lines) {
                        Text("הכול").tag(0)
                        Text("4K").tag(2160)
                        Text("1080p").tag(1080)
                        Text("720p").tag(720)
                    }
                    .pickerStyle(.segmented)
                    if addons.count > 1 {
                        Picker("תוסף", selection: $addon) {
                            Text("כל התוספים").tag("")
                            ForEach(addons, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                Picker("מקור מועדף", selection: Binding(get: { rules[model.match] }, set: { rules[model.match] = $0 })) { ForEach(SourceRule.allCases, id: \.self) { Text($0.name).tag($0) } }
                if model.sources.isEmpty {
                    HStack { Text(model.pending > 0 ? "מחפש מקורות…" : "אין מקורות"); Spacer(); if model.pending > 0 { ProgressView() } }.foregroundStyle(Color.secondary)
                }
                ForEach(shown) { s in
                    Button {
                        Haptics.click()
                        model.chose(s)
                        done()
                    } label: { row(s) }
                }
            }
            .onAppear { loaded = model.loadedText }
            .navigationTitle("מקורות · \(model.sources.count)")
            .navigationBarTitleDisplayMode(.inline)
            .closeKey()
        }
    }

    private func row(_ s: Source) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach([s.facts.dub ? "מדובב" : nil, s.facts.quality, s.facts.imax ? "IMAX" : nil, s.facts.hdr, s.facts.codec, s.facts.sound].compactMap { $0 }, id: \.self) { t in
                    Text(t).font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.65).padding(.horizontal, 6).padding(.vertical, 3).background(Capsule().fill(.white.opacity(0.14)))
                }
                Spacer(minLength: 0)
                if let z = s.sizeText { Text(z).font(.caption).lineLimit(1).fixedSize().foregroundStyle(Color.secondary) }
                if model.source == s { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            Text(s.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
            if model.source == s && !loaded.isEmpty { Text(loaded).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor) }
            if !s.detail.isEmpty { Text(s.detail).font(.caption).foregroundStyle(Color.secondary).lineLimit(6) }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// A name, its value, and under them a thin line with a white dot to pull.
private struct FillBar: View {
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: (Double) -> String
    @State private var loose: Double?           // between the steps
    @State private var rested: Task<Void, Never>?

    init(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double, text: @escaping (Double) -> String) {
        self.name = name
        _value = value
        self.range = range
        self.step = step
        self.text = text
    }

    private var part: Double { min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound))) }
    private func set(_ v: Double) {
        let to = min(range.upperBound, max(range.lowerBound, (v / step).rounded() * step))
        guard abs(to - value) > step / 2 else { return }
        value = to
        Haptics.tick()
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(text(value)).font(.system(size: 12.5, weight: .medium, design: .rounded)).monospacedDigit().foregroundStyle(.white.opacity(0.55))
            }
            GeometryReader { g in
                let dot: CGFloat = loose == nil ? 15 : 18
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16)).frame(height: 3)
                    Capsule().fill(.white.opacity(0.7)).frame(width: max(3, g.size.width * part), height: 3)
                    Circle().fill(.white).frame(width: dot, height: dot).shadow(color: .black.opacity(0.35), radius: 2.5, y: 1).padding(.leading, max(0, (g.size.width - dot) * part))
                }
                .frame(height: g.size.height)
                .animation(.easeOut(duration: 0.12), value: value)
                .animation(.easeOut(duration: 0.15), value: loose == nil)
            }
            .frame(height: 19)
        }
        .contentShape(Rectangle())
        .overlay {
            // The panels are in Hebrew, so it fills from the right.
            SidePan { by, width in
                let v = min(range.upperBound, max(range.lowerBound, (loose ?? value) - Double(by / width) * (range.upperBound - range.lowerBound)))
                loose = v
                set(v)
                rested?.cancel()
                rested = Task {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    if !Task.isCancelled { loose = nil }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(text(value))
        .accessibilityAdjustableAction { set(value + ($0 == .increment ? step : -step)) }
    }
}

private struct StyleBars: View {
    @Binding var style: SubtitleStyle
    var window = true           // the floating window has a size of its own
    var body: some View {
        FillBar("גודל", $style.size, 0.6...2, 0.05) { "\(Int(($0 * 100).rounded()))%" }
        FillBar("בהירות", Binding(get: { style.light ?? 1 }, set: { style.light = $0 }), 0.3...1, 0.05) { "\(Int(($0 * 100).rounded()))%" }
        FillBar("מיקום", $style.height, 0...0.45, 0.01) { $0 < 0.005 ? "למטה" : "\(Int(($0 * 100).rounded()))%" }
        FillBar("קו מתאר", Binding(get: { style.outline ?? 1 }, set: { style.outline = $0 }), 0...2, 0.1) { $0 < 0.05 ? "ללא" : "\(Int(($0 * 100).rounded()))%" }
        FillBar("רקע", $style.back, 0...0.9, 0.05) { $0 < 0.03 ? "ללא" : "\(Int(($0 * 100).rounded()))%" }
        if window { FillBar("גודל בחלון הצף", Binding(get: { style.pip ?? SubtitleStyle.usualPip }, set: { style.pip = $0 }), 0.7...2.2, 0.05) { "\(Int(($0 * 100).rounded()))%" } }
    }
}

struct StyleSection: View {
    @Binding var style: SubtitleStyle
    @State private var picking = false
    @State private var wrong: String?
    @State private var turn = 0
    var body: some View {
        Section("מראה") {
            ZStack {
                LinearGradient(colors: [Color(red: 0.2, green: 0.25, blue: 0.4), Color(red: 0.45, green: 0.3, blue: 0.3)], startPoint: .top, endPoint: .bottom)
                SubtitleText(text: "ככה ייראו הכתוביות.", style: style, screen: CGSize(width: 390, height: 390))
            }
            .frame(height: 92)
            .listRowInsets(EdgeInsets())
            StyleBars(style: $style)
            .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
            .listRowSeparator(.hidden)
            Picker("גופן", selection: Binding(get: { style.letters }, set: { style.face = $0 })) { ForEach(SubtitleStyle.faces, id: \.id) { Text($0.name).tag($0.id) } }.id(turn)
            Button(OwnFont.there ? "החלפת הגופן שלי" : "גופן משלי…") { picking = true }
                .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { r in
                    guard case .success(let u) = r else { return }
                    do { try OwnFont.take(u); style.face = "mine"; style.weight = nil; turn += 1; Haptics.success() } catch { wrong = (error as? OwnFont.Trouble)?.errorDescription ?? "הקובץ לא נפתח." }
                }
                .alert(wrong ?? "", isPresented: Binding(get: { wrong != nil }, set: { if !$0 { wrong = nil } })) { Button("הבנתי") {} }
            if OwnFont.there { Button("הסרת הגופן שלי", role: .destructive) { OwnFont.drop(); if style.face == "mine" { style.face = nil }; turn += 1 } }
            Picker("עובי", selection: Binding(get: { style.strength }, set: { style.weight = $0 })) {
                ForEach(0..<style.weights, id: \.self) { Text(SubtitleStyle.weights[$0]).tag($0) }
            }
            Picker("צבע", selection: $style.color) {
                ForEach(SubtitleStyle.colors.indices, id: \.self) { Text(SubtitleStyle.colors[$0].name).tag($0) }
            }
            Button("חזרה למראה הרגיל") { style = SubtitleStyle() }
        }
    }
}
