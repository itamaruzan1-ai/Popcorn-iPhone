import SwiftUI

/// What the TV plays, for the remote inside Popcorn. It asks the TV every few seconds while someone looks, and between the answers it runs on its own clock.
@MainActor
final class TVPlay: ObservableObject {
    static let shared = TVPlay()
    @Published var open = false                 // the whole remote
    @Published private(set) var match: MediaMatch?
    @Published private(set) var episode: Episode?
    @Published private(set) var playback: PlaybackPosition?
    @Published private(set) var more = false
    @Published private(set) var silent = false
    @Published private(set) var light: Int?     // the light of the room: 0 off, 1 the TV, 2 the ceiling too. nil: an older Popcorn there
    @Published private(set) var hue: Color?
    private var began = Date.distantPast        // when it was sent from here
    private var held = Date.distantPast         // a key was just pressed: an older answer doesn't turn it back

    /// Right after it was thrown there.
    func sent(_ m: MediaMatch, _ e: Episode?) {
        match = m
        episode = e
        playback = nil
        more = false
        silent = false
        began = Date()
    }

    func look() async {
        var nothing = 0, quiet = 0
        while !Task.isCancelled {
            let asked = Date()
            switch await TVLink.shared.act("") {
            case .on(let n):
                nothing = 0
                quiet = 0
                silent = false
                if held < asked { take(n) }
            case .nothing:
                nothing += 1
                if nothing >= 2, Date().timeIntervalSince(began) > 40 { return end() }
            case .silent:
                quiet += 1
                if quiet >= 3 { silent = true }
            }
            try? await Task.sleep(nanoseconds: playback == nil ? 2_000_000_000 : 5_000_000_000)
        }
    }
    private func take(_ n: TVLink.Playing) {
        match = n.match
        episode = n.episode
        more = n.more
        if light != n.light { light = n.light }
        let c = n.hue.map { Color(red: Double($0 >> 16 & 255) / 255, green: Double($0 >> 8 & 255) / 255, blue: Double($0 & 255) / 255) }
        if hue != c { hue = c }
        guard n.on, n.length > 0 else { return }
        let new = PlaybackPosition(position: n.at, duration: n.length, playing: !n.paused)
        // Its own clock is as good as the answer, unless it jumped.
        if let p = playback, p.playing == new.playing, abs(p.duration - new.duration) < 2, abs(p.current - new.current) < 2.5 { return }
        playback = new
    }
    private func end() {
        match = nil
        playback = nil
        open = false
        TVLink.shared.gone()
    }

    func press(_ a: TVAct) {
        if var p = playback {
            p.position = p.current
            p.date = Date()
            switch a {
            case .play: p.playing = true
            case .pause: p.playing = false
            case .back: p.position = max(0, p.position - 10)
            case .forward: p.position = min(p.duration, p.position + 10)
            default: break
            }
            playback = p
        }
        send(a.rawValue)
    }
    func seek(_ to: Double) {
        playback?.position = to
        playback?.date = Date()
        send("at:\(Int(to))")
    }
    func glow(_ mode: Int) {
        guard mode != light else { return }
        light = mode
        if mode == 0 { hue = nil }
        send("light:\(mode)")
    }
    func stop() { send("stop"); end() }
    private func send(_ what: String) {
        held = Date()
        Task {
            if case .silent = await TVLink.shared.act(what) { silent = true } else { silent = false }
            held = Date()
        }
    }
}

struct PlaybackPosition: Equatable {
    var position: Double
    var duration: Double
    var playing: Bool
    var date = Date()
    var current: Double { min(duration, position + (playing ? Date().timeIntervalSince(date) : 0)) }
}

/// Opens the remote over the pages, and closes it when the film is over.
struct TVRemoteHost: ViewModifier {
    @ObservedObject private var play = TVPlay.shared
    func body(content: Content) -> some View {
        content.sheet(isPresented: $play.open) {
            TVRemotePage()
                .environment(\.layoutDirection, .rightToLeft)
                .presentationDetents([.height(play.light == nil ? 400 : 484)])
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
                .preferredColorScheme(.dark)
        }
    }
}

/// The small bar over the pages while something plays on the TV. A tap opens the whole remote.
struct TVNowBar: View {
    @ObservedObject private var link = TVLink.shared
    @ObservedObject private var play = TVPlay.shared
    @Environment(\.scenePhase) private var phase
    @State private var hidden: String?
    @State private var busy = false

    var body: some View {
        ZStack {
            if let n = link.now, hidden != key(n) {
                let tv = n.device.kind == .tv
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Poster(url: n.match.poster, points: 34).frame(width: 34, height: 51).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tv ? "מתנגן בטלוויזיה" : "מתנגן ב\(n.device.title)").font(.caption2).foregroundStyle(.white.opacity(0.65))
                            Text([n.match.title, n.episode?.label].compactMap { $0 }.joined(separator: " · ")).font(.subheadline.weight(.semibold)).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if tv {
                            let on = play.playback?.playing ?? !n.paused
                            RemoteKey(icon: on ? "pause.fill" : "play.fill", size: 20, name: on ? "השהיה" : "נגינה") { play.press(on ? .pause : .play) }
                        } else {
                            Button(action: take) {
                                if busy { ProgressView().tint(.black).frame(width: 70) } else { Text("להמשיך כאן").font(.footnote.weight(.bold)) }
                            }
                            .foregroundStyle(.black).padding(.horizontal, 12).frame(height: 32).background(Capsule().fill(.white)).disabled(busy)
                        }
                        Button { withAnimation { hidden = key(n) } } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 30, height: 44) }.foregroundStyle(.white.opacity(0.6))
                            .accessibilityLabel("הסתרה")
                    }
                    .padding(.leading, 9).padding(.trailing, 8).padding(.vertical, 8)
                    if tv, let p = play.playback {
                        TimelineView(.periodic(from: .now, by: 5)) { _ in
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(.white.opacity(0.16))
                                    Rectangle().fill(.white).frame(width: g.size.width * min(1, p.current / max(1, p.duration)))
                                }
                            }
                        }
                        .frame(height: 2.5)
                    }
                }
                .foregroundStyle(.white)
                .background(Color(white: 0.15))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.7).allowsHitTesting(false))
                .contentShape(Rectangle())
                .onTapGesture { if tv { Haptics.tick(); play.open = true } }
                .padding(.horizontal, 14)
                .frame(maxWidth: 560)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: "\(phase == .active)\(link.now?.device.kind == .tv || play.open)") {
            // Only while someone looks.
            if phase == .active, link.now?.device.kind == .tv || play.open { await play.look() }
        }
    }
    private func key(_ n: TVLink.Now) -> String { n.match.id + (n.episode?.id ?? "") }
    private func take() {
        busy = true
        Task {
            do { try await TVLink.shared.take() } catch { await TVLink.shared.sync() }
            busy = false
        }
    }
}

private struct RemoteKey: View {
    let icon: String
    var size: CGFloat = 26
    let name: String
    let action: () -> Void
    var body: some View {
        Button { Haptics.click(); action() } label: {
            Image(systemName: icon).font(.system(size: size, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 44, maxWidth: size > 22 ? .infinity : 44).frame(height: 52).contentShape(Rectangle())
        }
        .buttonStyle(TileStyle())
        .foregroundStyle(.white)
        .accessibilityLabel(name)
    }
}

/// The light of the room, as in the player on the TV: off, behind the TV, or with the ceiling. What is on shines in the colour of the scene.
private struct RoomLight: View {
    let mode: Int
    let hue: Color?
    let choose: (Int) -> Void
    private static let kinds = [("lightbulb.slash", "כבוי"), ("tv", "טלוויזיה"), ("lamp.ceiling", "וגם תקרה")]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.kinds.indices, id: \.self) { i in
                let on = i == mode
                Button { Haptics.click(); choose(i) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: Self.kinds[i].0).font(.system(size: 15, weight: .semibold))
                        Text(Self.kinds[i].1).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.white.opacity(on ? 1 : 0.6))
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background {
                        if on {
                            let c = i == 0 ? Color.white : hue ?? Color(red: 1, green: 0.71, blue: 0.4)
                            Capsule().fill(c.opacity(i == 0 ? 0.2 : 0.42))
                                .shadow(color: i == 0 ? .clear : c.opacity(0.55), radius: 9)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(TileStyle())
                .accessibilityLabel("מצב אווירה: " + Self.kinds[i].1)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Capsule().fill(.white.opacity(0.1)))
        .animation(.easeInOut(duration: 0.3), value: mode)
        .animation(.easeInOut(duration: 1.2), value: hue)
    }
}

/// The remote for the film on the TV: what plays, the bar that is pulled, the keys and the sound. As in the remote app.
struct TVRemotePage: View {
    @ObservedObject private var play = TVPlay.shared
    @State private var scrub: Scrub?
    @State private var busy = false
    @State private var trouble: String?

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 0) {
                head
                    .opacity(scrub == nil ? 1 : 0)
                    .overlay { if let scrub { ScrubReadout(scrub: scrub).transition(.opacity) } }
                    .animation(.easeOut(duration: 0.15), value: scrub == nil)
                if let p = play.playback { PlaybackStrip(playback: p, scrub: $scrub).transition(.opacity) }
            }
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.white.opacity(0.08)))
            HStack(spacing: 0) {
                RemoteKey(icon: "gobackward.10", name: "10 שניות אחורה") { play.press(.back) }
                let on = play.playback?.playing ?? true
                RemoteKey(icon: on ? "pause.fill" : "play.fill", size: 38, name: on ? "השהיה" : "נגינה") { play.press(on ? .pause : .play) }
                RemoteKey(icon: "goforward.10", name: "10 שניות קדימה") { play.press(.forward) }
                if play.more { RemoteKey(icon: "forward.end.fill", size: 23, name: "הפרק הבא") { play.press(.next) } }
            }
            .environment(\.layoutDirection, .leftToRight)
            HStack(spacing: 0) {
                RemoteKey(icon: "speaker.minus.fill", size: 23, name: "הנמכה") { play.press(.softer) }
                RemoteKey(icon: "speaker.slash.fill", size: 23, name: "השתקה") { play.press(.mute) }
                RemoteKey(icon: "speaker.plus.fill", size: 23, name: "הגברה") { play.press(.louder) }
            }
            .background(Capsule().fill(.white.opacity(0.1)))
            .environment(\.layoutDirection, .leftToRight)
            if let l = play.light { RoomLight(mode: l, hue: play.hue) { play.glow($0) }.transition(.opacity) }
            HStack(spacing: 10) {
                Button(action: take) {
                    Group { if busy { ProgressView().tint(.black) } else { Label("להמשיך כאן", systemImage: Pad.on ? "ipad" : "iphone") } }
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 44).background(Capsule().fill(.white))
                }
                .disabled(busy || play.playback == nil)
                Button { Haptics.strong(); play.stop() } label: {
                    Label("סיום", systemImage: "stop.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 20).frame(height: 44).background(Capsule().fill(.white.opacity(0.12)))
                }
            }
            .buttonStyle(TileStyle())
            if let t = trouble { Text(t).font(.footnote).foregroundStyle(.white.opacity(0.7)) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
        .frame(maxWidth: 560, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.25), value: play.playback == nil)
        .interactiveDismissDisabled(scrub != nil)
    }

    private var head: some View {
        HStack(spacing: 12) {
            Poster(url: play.match?.poster).frame(width: 48, height: 72).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(play.silent ? "הטלוויזיה לא עונה" : play.playback == nil ? "עולה בטלוויזיה…" : "מתנגן בטלוויזיה").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                Text(play.match?.title ?? "").font(.system(size: 16, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                if let e = play.episode { Text([e.label, e.name].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
    }

    private func take() {
        busy = true
        trouble = nil
        Task {
            do {
                try await TVLink.shared.take()
                play.open = false
            } catch { trouble = error.localizedDescription }
            busy = false
        }
    }
}

// MARK: - the bar, as it is in the remote app

/// The bar is held: where it points, and how finely it moves.
struct Scrub: Equatable {
    var time: Double
    var step = 0

    static let names = ["גרירה רגילה · למטה לדיוק", "חצי מהירות", "רבע מהירות", "מדויק"]
    /// How far below the bar each finer step begins.
    static let starts: [CGFloat] = [36, 92, 148]
}

/// Large and above the bar, where the finger can't cover it.
private struct ScrubReadout: View {
    let scrub: Scrub

    var body: some View {
        let s = Int(scrub.time)
        VStack(spacing: 2) {
            Text(s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60))
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
            Text(Scrub.names[scrub.step])
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.15), value: scrub.step)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// How far the movie got, how long is left and when it ends. Hold the bar for a moment to drag it;
/// pull the finger down for finer steps, as in Apple's player, Infuse and VLC.
private struct PlaybackStrip: View {
    let playback: PlaybackPosition
    @Binding var scrub: Scrub?                  // set while the bar is held
    @State private var last: CGFloat?
    @State private var gain: Double = 1
    @State private var moved = false
    @State private var waiting: Task<Void, Never>?      // the finger rests on it
    @GestureState private var touching = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let at = scrub?.time ?? playback.current
            let left = max(0, playback.duration - at)
            VStack(spacing: 6) {
                bar(at / max(1, playback.duration))
                HStack {
                    Text(remaining(left))
                    Spacer()
                    Text("מסתיים ב־\(Self.hour.string(from: timeline.date.addingTimeInterval(left)))")
                }
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.65))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .environment(\.layoutDirection, .rightToLeft)
        .accessibilityElement(children: .combine)
        // A call or a notification can cut the touch off; then nothing moves.
        .onChange(of: touching) { _, on in if !on { waiting?.cancel(); waiting = nil; DispatchQueue.main.async { scrub = nil } } }
        .onDisappear { scrub = nil }
    }

    private static let hour: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// Fills from right to left, so its end is right above "ends at".
    private func bar(_ part: Double) -> some View {
        GeometryReader { g in
            let held = scrub != nil
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(.white).frame(width: max(4, g.size.width * min(1, max(0, part))))
                    // What can be pulled is seen.
                    .overlay(alignment: .trailing) { Circle().fill(.white).frame(width: 13, height: 13).alignmentGuide(.trailing) { $0[HorizontalAlignment.center] }.opacity(held ? 0 : 1) }
            }
            .frame(height: held ? 12 : 4)
            .frame(maxHeight: .infinity)
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: held)
            .contentShape(Rectangle())
            .highPriorityGesture(hold(width: g.size.width))
        }
        .frame(height: 40)
        .padding(.vertical, -7)
    }

    /// A short hold, as in the remote app, or simply pulling sideways. It goes before the sheet's own gesture: otherwise the sheet
    /// takes the finger when it goes down for a finer step.
    private func hold(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, on, _ in on = true }
            .onChanged { drag in
                if scrub == nil {
                    if waiting == nil {
                        waiting = Task {
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            if !Task.isCancelled, touching, scrub == nil { take() }
                        }
                    }
                    guard abs(drag.translation.width) > 7 else { return }
                    take()
                    last = drag.location.x
                }
                move(drag, width: width)
            }
            .onEnded { _ in
                waiting?.cancel()
                waiting = nil
                guard let to = scrub?.time else { return }
                if moved { TVPlay.shared.seek(to) }
                Haptics.tap()
                scrub = nil
            }
    }
    private func take() {
        last = nil
        gain = 1
        moved = false
        scrub = Scrub(time: playback.current)
        Haptics.strong()
    }

    private func move(_ drag: DragGesture.Value, width: CGFloat) {
        let x = drag.location.x
        defer { last = x }
        guard let before = last, var now = scrub else { return }
        if abs(drag.translation.width) > 4 { moved = true }

        // The lines between the steps give a little on the way back, so they don't flicker.
        var step = 0
        for (i, start) in Scrub.starts.enumerated()
            where drag.location.y > start - (now.step > i ? 10 : 0) { step = i + 1 }
        if step != now.step {
            now.step = step
            Haptics.click()
        }

        let perPoint = playback.duration / Double(max(1, width))
        // The finest step is about a second per point, however long the movie is.
        let wanted = [1, 0.5, 0.25, min(0.12, 0.8 / max(0.1, perPoint))][step]
        gain += (wanted - gain) * 0.5
        // Relative to where the movie is, never a jump to the finger. Left is forward.
        let to = min(playback.duration, max(0, now.time - Double(x - before) * perPoint * gain))
        let notch: Double = step == 3 ? 10 : step == 0 ? 300 : 60
        if Int(to / notch) != Int(now.time / notch) { Haptics.tick() }
        now.time = to
        scrub = now
    }

    private func remaining(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded(.up))
        if seconds < 60 { return "נותרה פחות מדקה" }
        if m < 60 { return "נותרו \(m) דק׳" }
        let h = m / 60, rest = m % 60
        let hours = h == 1 ? "שעה" : h == 2 ? "שעתיים" : "\(h) שעות"
        return (h == 1 ? "נותרה " : "נותרו ") + hours + (rest == 0 ? "" : " ו־\(rest) דק׳")
    }
}
