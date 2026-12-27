import AVFoundation
import SwiftUI

/// Opens the player over everything.
@MainActor
final class PlayerCenter: ObservableObject {
    static let shared = PlayerCenter()
    @Published var request: PlayRequest?
    @Published var settings = false
    @Published var noAddons: MediaMatch?

    func play(_ m: MediaMatch, episode: Episode? = nil, choose: Bool = false) {
        Haptics.click()
        guard AddonStore.shared.addons.contains(where: \.on) else {
            noAddons = m
            return
        }
        request = PlayRequest(match: m, episode: episode, choose: choose)
    }
}

extension View {
    /// The player, the settings, and what to do before there are add-ons.
    func playerHost() -> some View { modifier(PlayerHost()) }
}

private struct PlayerHost: ViewModifier {
    @ObservedObject private var center = PlayerCenter.shared
    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $center.request) { PlayerPage(request: $0) }
            .sheet(isPresented: $center.settings) { SettingsPage() }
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
    @State private var arrived = false          // "הכתוביות נטענו"
    @State private var told = 0
    @State private var before = 1.0             // the speed before a long press

    @State private var fastLocked = false
    @State private var askTV = false
    @State private var beside = false           // there is room for a panel next to the picture
    private var card: Panel? { beside ? sheet : nil }
    private var keysOn: Bool { shown && !locked && !curtain && card == nil }

    enum Panel: String, Identifiable { case sources, words, sound, episodes; var id: String { rawValue } }
    private struct Hand { var kind: Kind; var from: Double; var now: Double; enum Kind { case seek, light, volume } }

    init(request: PlayRequest) { _model = StateObject(wrappedValue: PlayerModel(request)) }

    var body: some View {
        GeometryReader { g in
            ZStack {
                VolumeKnob().frame(width: 100, height: 30).clipped().allowsHitTesting(false)       // under the picture, where nobody sees it
                Color.black
                if let e = model.engine { EngineSurface(engine: e) }
                if !model.floating && !model.standing { Words(clock: model.clock, style: model.style, screen: g.size, lifted: keysOn && model.stage == .on)
                        .padding(.trailing, card == nil ? 0 : Self.cardSize(g.size).width + 24) }
                FingerPad(tell: finger).accessibilityHidden(true)
                if model.floating { Label("הסרט בחלון הצף", systemImage: "pip.enter").font(.headline).foregroundStyle(.white.opacity(0.7)).allowsHitTesting(false).offset(y: 80) }
                if model.waiting && model.stage == .on { Filling(clock: model.clock) }
                feedback
                // Always there, and only fades: what is taken off the page goes at once, and that hurts the eyes.
                keys(g.size, Self.edges)
                    .opacity(keysOn ? 1 : 0)
                    .animation(.easeInOut(duration: 0.38), value: keysOn)
                    .allowsHitTesting(keysOn)
                    .accessibilityHidden(!keysOn)
                if fastLocked { lockedSpeed.transition(.opacity) }
                if locked && shown { unlock.transition(.opacity) }
                if curtain { WaitingShow(model: model, choose: { sheet = .sources }, close: leave, turn: lie) { curtain = false; rest() } }
                if arrived { wordsNote.transition(.scale(scale: 0.8).combined(with: .opacity)) }
                if let r = model.remark, !curtain { remark(r) }
                if let p = card { sidePanel(p, g.size) }
            }
            .onChange(of: g.size, initial: true) { _, s in beside = Pad.on || s.width > s.height }
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: card)
        }
        .ignoresSafeArea()
        .environment(\.layoutDirection, .leftToRight)       // time runs from left to right, also in Hebrew
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(!shown)
        .persistentSystemOverlays(shown ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .sheet(item: Binding(get: { beside ? nil : sheet }, set: { if !beside { sheet = $0 } }), onDismiss: rest) { p in
            panel(p)
            .environment(\.layoutDirection, .rightToLeft)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .preferredColorScheme(.dark)
        }
        .onAppear {
            if !Pad.on { PopcornDelegate.turns = [.landscape, .portrait] }
            rest()
        }
        .alert("להמשיך בטלוויזיה?", isPresented: $askTV) {
            Button("להמשיך") { toTV() }
            Button("ביטול", role: .cancel) {}
        } message: {
            Text("\([model.title, model.episode?.label].compactMap { $0 }.joined(separator: ", ")) ימשיך מהדקה \(clockText(model.clock.time)), והנגן כאן ייסגר.")
        }
        .onChange(of: keysOn) { _, on in if on { model.peekReady() } }
        .onChange(of: model.wordsHere) { _, _ in tellWords() }
        .onChange(of: curtain) { _, on in if !on { tellWords() } }
        .onChange(of: model.closing) { _, on in if on { leave() } }
        .onChange(of: model.paused) { _, on in if on { withAnimation { shown = true } } else { rest() } }
        .onChange(of: model.stage) { _, s in
            if s == .choosing { sheet = .sources }
            if s == .on { rest() } else { curtain = true }
        }
    }

    @ViewBuilder private func panel(_ p: Panel) -> some View {
        switch p {
        case .sources: SourcesPanel(model: model) { sheet = nil; rest() }
        case .words: WordsPanel(model: model)
        case .sound: SoundPanel(model: model)
        case .episodes: EpisodesPanel(model: model) { sheet = nil; rest() }
        }
    }
    private static func cardSize(_ s: CGSize) -> CGSize {
        CGSize(width: min(Pad.on ? 430 : 370, s.width * 0.46), height: min(640, s.height - (Pad.on ? 120 : 24)))
    }
    /// The film goes on beside it. A tap on the film puts it away.
    private func sidePanel(_ p: Panel, _ size: CGSize) -> some View {
        let c = Self.cardSize(size), side = max(16, max(Self.edges.left, Self.edges.right) - 12)
        func away() { sheet = nil; rest() }
        return ZStack(alignment: .trailing) {
            Color.black.opacity(0.001).onTapGesture(perform: away).accessibilityHidden(true)
            panel(p)
                .environment(\.closePanel, away)
                .environment(\.layoutDirection, .rightToLeft)
                .scrollContentBackground(.hidden)
                .background(Color(white: 0.08).opacity(0.5))
                .background(.ultraThinMaterial)
                .frame(width: c.width, height: c.height)
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.7).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.4), radius: 24)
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

    /// Once, when the film begins, the picture lies down.
    private func lie() {
        guard !lain else { return }
        lain = true
        if Self.upright { PopcornDelegate.turn([.landscape, .portrait], now: .landscapeRight) }
    }
    private static var upright: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation.isPortrait ?? true
    }

    private func toTV() {
        Handoff.shared.toTV(model.match, episode: model.episode, at: model.clock.time) { ok in
            if ok { leave() } else { model.say("צריך את האפליקציה שלט, בגרסה האחרונה") }
        }
    }

    private func leave() {
        if let light { UIScreen.main.brightness = light }
        model.close()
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
        if case .hold(false) = m {
            if fast { fast = false; if !fastLocked { model.rate = before } }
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
        case .hold:
            guard !model.paused, hand == nil, !fastLocked else { return }
            before = 1
            fast = true
            model.rate = 2
            Haptics.strong()
        case .slide(let by):
            // Held and pulled down: it stays at double speed also without the finger. To the side: slower or faster.
            guard fast, !fastLocked else { return }
            if by.y > 70, by.y > abs(by.x) {
                model.rate = 2
                Haptics.strong()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { fastLocked = true }
                return
            }
            guard abs(by.x) > abs(by.y) else { return }
            let v = min(4, max(0.5, 2 + (by.x / 45).rounded() * 0.25))
            if v != model.rate { Haptics.tick(); model.rate = v }
        case .pinch(let on):
            if model.filled != on { Haptics.tick(); model.filled = on; model.say(on ? "ממלא את המסך" : "התמונה המלאה") }
        case .drag(let from, let by, let first): drag(from, by, first, size)
        default: break
        }
    }

    private func hop(_ sign: Double) {
        Haptics.click()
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
            if fast {
                VStack {
                    Label("×\(model.rate.formatted())", systemImage: "forward.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 36).plateKey(Capsule())
                    Spacer()
                }
                .padding(.top, 24)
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
            LinearGradient(stops: [.init(color: .black.opacity(0.65), location: 0), .init(color: .clear, location: 0.3), .init(color: .clear, location: 0.6),
                                   .init(color: .black.opacity(0.75), location: 1)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    key("xmark", "סגירה") { leave() }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.title).font(.headline).lineLimit(1)
                        if let s = model.subtitle { Text(s).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                    }
                    .foregroundStyle(.white)
                    Spacer(minLength: 8)
                    if wide {
                        TimelineView(.everyMinute) { c in Text(c.date, format: .dateTime.hour().minute()).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.75)) }
                            .padding(.trailing, 6)
                    }
                    if model.stage == .on {
                        key("tv", "להמשיך בטלוויזיה") { askTV = true }
                        key(model.filled ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", "גודל התמונה") { model.filled.toggle() }
                        if model.engine?.floats == true { key("pip.enter", "חלון צף") { model.float() } }
                    }
                }
                .padding(.top, wide ? 22 : edges.top + 6)
                Spacer()
                if model.stage == .on {
                    VStack(spacing: wide ? 6 : 14) {
                        SeekBar(clock: model.clock, glimpse: model.glimpse, length: model.length, short: model.health == 0, seek: { model.seek($0) }, peek: { model.peek($0) }, touched: { hiding?.cancel() }, left: rest)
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
                    key("lock", "נעילת המסך") {
                        locked = true
                        model.say("המסך נעול")
                        rest()
                    }
                    Spacer()
                    if !Pad.on { key("rotate.right", "סיבוב המסך") { PopcornDelegate.turn([.landscape, .portrait], now: wide ? .portrait : .landscapeRight) } }
                }
                .padding(.horizontal, side)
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
        key("list.bullet.rectangle", "מקורות") { sheet = .sources }
        if model.isTV { key("square.stack.fill", "כל הפרקים") { sheet = .episodes } }
        if let n = model.next { key("forward.end.fill", "הפרק הבא") { model.go(n) } }
    }
    @ViewBuilder private var tracks: some View {
        key("waveform", "קול") { sheet = .sound }
        key("captions.bubble", "כתוביות") { sheet = .words }
    }

    private func key(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).frame(width: 44, height: 44).plateKey(Circle())
            .press(name) { rest(); action() }
    }

    private func small(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Image(systemName: symbol).font(.system(size: 21, weight: .semibold)).foregroundStyle(.white).frame(width: 50, height: 50).plateKey(Circle())
            .press(name) { rest(); action() }
    }

    /// Double speed that stays without a finger. A tap gives the usual one back.
    private var lockedSpeed: some View {
        VStack {
            HStack(spacing: 8) {
                Image(systemName: "forward.fill")
                Text("×2 נעול")
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.7))
            }
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 16).frame(height: 38).plateKey(Capsule())
            .press("חזרה למהירות רגילה") {
                withAnimation { fastLocked = false }
                model.rate = 1
            }
            Spacer()
        }
        .environment(\.layoutDirection, .rightToLeft)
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

/// The words of the add-ons' subtitles, over the picture.
private struct Words: View {
    @ObservedObject var clock: PlayerClock
    let style: SubtitleStyle
    let screen: CGSize
    let lifted: Bool            // above the keys while they are shown
    var body: some View {
        VStack {
            Spacer()
            SubtitleText(text: clock.words, style: style, screen: screen)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, max(screen.height * style.height, lifted ? (screen.width > screen.height ? 128 : 220) : 0))
        .animation(.easeOut(duration: 0.2), value: lifted)
        .allowsHitTesting(false)
    }
}

/// It stopped to load: how much of what it waits for is here.
private struct Filling: View {
    @ObservedObject var clock: PlayerClock
    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.large).tint(.white)
            if clock.filled > 0 && clock.filled < 100 { Text("\(clock.filled)%").font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white).shadow(color: .black, radius: 4) }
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
                        .animation(.easeInOut(duration: 0.8), value: short)
                    Capsule().fill(.white).frame(width: w * part)
                    Capsule().fill(.white).frame(width: 4, height: held == nil ? 18 : 26).shadow(color: .black.opacity(0.5), radius: 3)
                        .frame(height: 0).offset(x: min(w - 4, max(0, w * part - 2)))
                }
                .frame(height: held == nil ? 6 : 12)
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
            if s != step { step = s; Haptics.click() }
            let perPoint = length / Double(width)
            // The finest step is about a second per point, however long the film is.
            let wanted = [1, 0.5, 0.25, min(0.12, 0.8 / max(0.1, perPoint))][step]
            gain += (wanted - gain) * 0.5
            let was = held ?? clock.time, to = min(length - 1, max(0, was + Double(across) * perPoint * gain))
            let notch: Double = step == 3 ? 10 : step == 0 ? 300 : 60
            if Int(to / notch) != Int(was / notch) { Haptics.tick() }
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
/// Dark plates for the keys of the player. Glass doesn't fade with the page, it vanishes.
private extension View {
    func plateKey<S: InsettableShape>(_ shape: S) -> some View {
        background(shape.fill(Color(white: 0.1).opacity(0.66))).overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.7).allowsHitTesting(false))
    }
}

// MARK: - panels

private struct EpisodesPanel: View {
    @ObservedObject var model: PlayerModel
    let done: () -> Void
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    if let id = model.match.tmdb, !model.seasons.isEmpty {
                        EpisodesView(show: id, seasons: model.seasons, busy: false, scrollTo: { target in withAnimation { proxy.scrollTo(target, anchor: .center) } }) { e in
                            Haptics.click()
                            done()
                            if e.id != model.episode?.id { model.go(e) }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    } else { ProgressView().padding(60) }
                }
            }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .closeKey()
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
                if model.sources.isEmpty {
                    HStack { Text(model.pending > 0 ? "מחפש מקורות…" : "אין מקורות"); Spacer(); if model.pending > 0 { ProgressView() } }.foregroundStyle(Color.secondary)
                }
                ForEach(shown) { s in
                    Button {
                        Haptics.click()
                        model.take(s)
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
                    Text(t).font(.caption2.bold()).padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(.white.opacity(0.14)))
                }
                Spacer(minLength: 0)
                if let z = s.sizeText { Text(z).font(.caption).foregroundStyle(Color.secondary) }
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

private struct WordsPanel: View {
    @ObservedObject var model: PlayerModel
    @State private var every = false            // all languages
    @State private var tab = 0

    private var all: [Track] { model.tracks.filter { $0.kind == .subtitle } }
    /// The owner's language; English only where there is none in it.
    private var shown: Set<String> {
        let mine = Prefs.language.isEmpty ? "he" : Prefs.language
        return all.contains { $0.language == mine } || model.outer.contains { $0.language == mine } ? [mine] : ["en"]
    }
    private var inside: [Track] { every ? all : all.filter { shown.contains($0.language) || $0.on } }
    private var outer: [OuterSubtitle] { every ? model.outer : model.outer.filter { shown.contains($0.language) || $0 == model.picked } }

    var body: some View {
        NavigationStack {
            Form {
                Picker("", selection: $tab) {
                    Text("כתוביות").tag(0)
                    Text("סנכרון").tag(1)
                    Text("מראה").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                if tab == 0 { Section {
                    choice("ללא כתוביות", nil, model.picked == nil && !all.contains(where: \.on)) { model.pick(nil) }
                    ForEach(inside) { t in choice(Language.name(t.language), ["בתוך הסרטון", t.name].filter { !$0.isEmpty }.joined(separator: " · "), t.on) { model.pick(t) } }
                    ForEach(outer) { s in choice(Language.name(s.language), [model.broken[s.id], s.addon, s.name].compactMap { $0 }.joined(separator: " · "), model.picked == s) { model.pick(s) } }
                    if !every && model.outer.count + all.count > outer.count + inside.count { Button("שפות אחרות") { every = true }.font(.footnote) }
                } }
                if tab == 1 { Section {
                    Button { model.fit(asked: true) } label: {
                        HStack {
                            Label("סנכרון אוטומטי", systemImage: "wand.and.stars")
                            Spacer()
                            switch model.fitting {
                            case .working: ProgressView()
                            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            default: EmptyView()
                            }
                        }
                    }
                    .disabled(model.picked == nil || model.fitting == .working)
                } footer: {
                    switch model.fitting {
                    case .working: Text("משווה את הכתוביות לסרטון…")
                    case .done(let by): Text(abs(by) < 0.25 ? "הכתוביות כבר היו במקום." : "הכתוביות הוזזו ב-\(String(format: "%.1f", abs(by))) שניות \(by > 0 ? "קדימה" : "אחורה"), לאורך כל הסרט.")
                    case .none(let why): Text(why)
                    case .idle: Text(model.picked == nil ? "הסנכרון הוא לכתוביות שמגיעות מהתוספים. אלה שבתוך הסרטון כבר מסונכרנות." : "לפי הזמנים של הכתוביות שבתוך הסרטון, בכל שפה.")
                    }
                }
                Section("תיקון ידני") {
                    HStack(spacing: 6) {
                        shift(-0.5)
                        shift(-0.1)
                        VStack(spacing: 1) {
                            Text(model.delay == 0 ? "0" : (model.delay > 0 ? "+" : "−") + String(format: "%.1f", abs(model.delay))).font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                            Text(model.delay == 0 ? "שניות" : model.delay > 0 ? "מאוחר יותר" : "מוקדם יותר").font(.caption2).foregroundStyle(Color.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        shift(0.1)
                        shift(0.5)
                    }
                    if model.canChoose { NavigationLink("לפי שורה: לוחצים על מה שאומרים עכשיו") { LinesPanel(model: model) } }
                    if model.synced { Label("סונכרן לבד לפי הכתוביות שבתוך הסרטון", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(Color.secondary) }
                    if model.delay != 0 { Button("איפוס") { model.shift(0) } }
                } }
                if tab == 2 { StyleSection(style: $model.style) }
            }
            .navigationTitle("כתוביות")
            .navigationBarTitleDisplayMode(.inline)
            .closeKey()
        }
    }

    private func shift(_ d: Double) -> some View {
        Button {
            Haptics.tick()
            model.shift(model.delay + d)
        } label: {
            Text((d > 0 ? "+" : "−") + abs(d).formatted()).font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                .frame(width: 46, height: 40).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(d > 0 ? "לאחר ב-\(d.formatted()) שניות" : "להקדים ב-\(abs(d).formatted()) שניות")
    }

    private func choice(_ name: String, _ more: String?, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tick()
            action()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(Color.primary)
                    if let more, !more.isEmpty { Text(more).font(.caption).foregroundStyle(Color.secondary).lineLimit(2) }
                }
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
    }
}

/// The lines around this moment. The one that is heard is pressed, and the rest follow it.
private struct LinesPanel: View {
    @ObservedObject var model: PlayerModel
    @State private var lines: [Cue] = []

    var body: some View {
        ScrollViewReader { proxy in
            List(Array(lines.enumerated()), id: \.offset) { i, c in
                Button {
                    Haptics.strong()
                    model.now(c)
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Text(clockText(c.from + model.delay)).font(.caption).monospacedDigit().foregroundStyle(Color.secondary).frame(width: 58, alignment: .leading)
                        Text(c.text).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
                    }
                }
                .id(i)
            }
            .onAppear {
                lines = model.around
                let t = model.clock.time - model.delay
                if let i = lines.lastIndex(where: { $0.from <= t }) { DispatchQueue.main.async { proxy.scrollTo(i, anchor: .center) } }
            }
        }
        .modifier(SeeThrough())
        .navigationTitle("מה אומרים עכשיו?")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A value that is its own slider: the name is written inside, and a finger that goes sideways fills it.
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
    private func words(_ color: Color) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(text(value)).monospacedDigit()
        }
        .font(.system(size: 15, weight: .semibold)).foregroundStyle(color).lineLimit(1).padding(.horizontal, 14).frame(maxHeight: .infinity)
    }
    private func set(_ v: Double) {
        let to = min(range.upperBound, max(range.lowerBound, (v / step).rounded() * step))
        guard abs(to - value) > step / 2 else { return }
        value = to
        Haptics.tick()
    }

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Color.white.opacity(0.12)
                words(.white)
                // The same words in black, only where it is full.
                ZStack(alignment: .leading) { Color.white; words(.black).frame(width: g.size.width) }
                    .frame(width: g.size.width * part, alignment: .leading).clipped()
            }
            .animation(.easeOut(duration: 0.12), value: value)
        }
        .frame(height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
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

struct StyleSection: View {
    @Binding var style: SubtitleStyle
    var body: some View {
        Section("מראה") {
            ZStack {
                LinearGradient(colors: [Color(red: 0.2, green: 0.25, blue: 0.4), Color(red: 0.45, green: 0.3, blue: 0.3)], startPoint: .top, endPoint: .bottom)
                SubtitleText(text: "ככה ייראו הכתוביות.", style: style, screen: CGSize(width: 390, height: 390))
            }
            .frame(height: 92)
            .listRowInsets(EdgeInsets())
            Group {
                FillBar("גודל", $style.size, 0.6...2, 0.05) { "\(Int(($0 * 100).rounded()))%" }
                FillBar("בהירות", Binding(get: { style.light ?? 1 }, set: { style.light = $0 }), 0.3...1, 0.05) { "\(Int(($0 * 100).rounded()))%" }
                FillBar("היסט אנכי", $style.height, 0...0.45, 0.01) { $0 < 0.005 ? "למטה" : "\(Int(($0 * 100).rounded()))%" }
                FillBar("קו מתאר", Binding(get: { style.outline ?? 1 }, set: { style.outline = $0 }), 0...2, 0.1) { $0 < 0.05 ? "ללא" : "\(Int(($0 * 100).rounded()))%" }
                FillBar("רקע", $style.back, 0...0.9, 0.05) { $0 < 0.03 ? "ללא" : "\(Int(($0 * 100).rounded()))%" }
                FillBar("גודל בחלון הצף", Binding(get: { style.pip ?? SubtitleStyle.usualPip }, set: { style.pip = $0 }), 0.7...2.2, 0.05) { "\(Int(($0 * 100).rounded()))%" }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
            .listRowSeparator(.hidden)
            Toggle("אותיות עבות", isOn: Binding(get: { style.bold == true }, set: { style.bold = $0 }))
            Picker("צבע", selection: $style.color) {
                ForEach(SubtitleStyle.colors.indices, id: \.self) { Text(SubtitleStyle.colors[$0].name).tag($0) }
            }
            Button("חזרה למראה הרגיל") { style = SubtitleStyle() }
        }
    }
}

private struct SoundPanel: View {
    @ObservedObject var model: PlayerModel
    var body: some View {
        NavigationStack {
            List {
                let sounds = model.tracks.filter { $0.kind == .audio }
                if sounds.isEmpty { Text("אין מידע על פסי הקול").foregroundStyle(Color.secondary) }
                ForEach(sounds) { t in
                    Button {
                        Haptics.tick()
                        model.pick(t)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Language.name(t.language)).foregroundStyle(Color.primary)
                                if !t.name.isEmpty { Text(t.name).font(.caption).foregroundStyle(Color.secondary) }
                            }
                            Spacer()
                            if t.on { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                    }
                }
            }
            .navigationTitle("קול")
            .navigationBarTitleDisplayMode(.inline)
            .closeKey()
        }
    }
}
