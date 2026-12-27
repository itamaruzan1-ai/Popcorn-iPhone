import SwiftUI

/// The remote's popcorn, while a source is being found: it bursts from behind the poster and fills the bottom of the screen.
/// When the film is really there the poster grows once toward you and opens onto it.
struct WaitingShow: View {
    @ObservedObject var model: PlayerModel
    let choose: () -> Void
    let close: () -> Void
    let turn: () -> Void
    let gone: () -> Void
    @StateObject private var art = PosterArt()
    @State private var world = PopcornWorld()
    @State private var start = Date()
    @State private var finale: Date?
    @State private var logo: UIImage?
    @State private var named = false

    private var trouble: String? { if case .trouble(let t) = model.stage { return t } else { return nil } }
    /// Popcorn pops only once there is something to play. Until then it only gets warm.
    private var hot: Bool { model.stage == .starting || model.stage == .on }
    private var line: String {
        switch model.stage {
        case .looking: return "מחפש מקורות…"
        case .choosing: return "איזה מקור להפעיל?"
        case .starting: return model.tried > 1 ? "מנסה מקור \(model.tried)…" : "מפעיל…"
        case .on: return "מתחיל! צפייה נעימה"
        case .trouble(let t): return t
        }
    }

    var body: some View {
        GeometryReader { g in
            TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
                let _ = popcorn(g.size, timeline.date)
                scene(g.size, timeline.date)
            }
            keys(g.size)
        }
        .ignoresSafeArea()
        .environment(\.layoutDirection, .leftToRight)
        .task { await art.load(model.match.poster) }
        .task {
            let i = await TitleLogo.image(for: model.match)
            withAnimation(.easeOut(duration: 0.3)) { logo = i; named = true }
        }
        .task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if logo == nil { withAnimation(.easeOut(duration: 0.3)) { named = true } }
        }
        .onChange(of: hot) { _, on in if on { world.reset(); start = Date() } }
        .task(id: model.stage == .on) {
            guard model.stage == .on else {
                if finale != nil { finale = nil; world.reset(); start = Date() }
                return
            }
            finale = Date()
            Haptics.strong()
            do {
                try await Task.sleep(nanoseconds: 850_000_000)
                turn()
                try await Task.sleep(nanoseconds: 550_000_000)
            } catch { return }
            gone()
        }
    }

    // MARK: the scene

    private struct Place { let poster: CGRect; let text: CGFloat }

    /// Lying down there is less height: a smaller poster, higher up.
    private func place(_ size: CGSize) -> Place {
        let wide = size.width > size.height
        let h = wide ? size.height * 0.46 : 270, w = h / 1.5, y = size.height * (wide ? 0.32 : 0.42)
        return Place(poster: CGRect(x: (size.width - w) / 2, y: y - h / 2, width: w, height: h), text: y + h / 2 + (wide ? 14 : 24))
    }

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    private func scene(_ size: CGSize, _ now: Date) -> some View {
        let p = place(size), e = finale.map { now.timeIntervalSince($0) } ?? -1
        let grow = e > 0 ? 1 - pow(1 - Self.clamp(e / 0.95), 3) : 0, leave = Self.clamp((e - 0.85) / 0.4)
        let big = min(Double(size.width) * 0.82, Double(size.height) * 0.8 / 1.5)
        let width = Double(p.poster.width) + (big - Double(p.poster.width)) * grow + big * 0.25 * leave
        let y = Double(p.poster.midY) + (Double(size.height) / 2 - Double(p.poster.midY)) * grow
        let wide = size.width > size.height
        return ZStack {
            Color.black
            RadialGradient(colors: [Color(red: 0.75, green: 0.1, blue: 0.12).opacity(0.5), .clear], center: .init(x: 0.5, y: 0.4), startRadius: 10, endRadius: 380)
                .opacity(1 - Self.clamp(e / 0.8))
            if !hot && trouble == nil { warmth(size, now) }
            if hot { layer(false, size, now, e) }
            VStack(spacing: wide ? 6 : 12) {
                if let logo {
                    Image(uiImage: logo).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 310, maxHeight: wide ? 56 : 100).accessibilityLabel(model.title)
                } else {
                    Text(model.title).font(wide ? .title2.bold() : .largeTitle.bold()).lineLimit(2).minimumScaleFactor(0.6).opacity(named ? 1 : 0)
                }
                if let s = model.subtitle { Text(s).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1) }
                Text(line).font(.headline).foregroundStyle(.white.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            }
            .environment(\.layoutDirection, .rightToLeft)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .background { RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.black.opacity(0.6)).padding(-16).blur(radius: 12) }
            .frame(width: max(0, size.width - 56), height: 190, alignment: .top)
            .position(x: size.width / 2, y: p.text + 95)
            .opacity(1 - Self.clamp(e / 0.25))
            poster(CGFloat(width))
                .rotation3DEffect(.degrees(e > 0 ? -16 * sin(Self.clamp(e / 0.95) * .pi) : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.35)
                .shadow(color: .black.opacity(0.6), radius: 30, y: 14)
                .position(x: size.width / 2, y: CGFloat(y))
            if hot { layer(true, size, now, e) }
        }
        .opacity(1 - leave)
    }

    /// The heat under it, breathing.
    private func warmth(_ size: CGSize, _ now: Date) -> some View {
        let p = 0.5 + 0.5 * sin(now.timeIntervalSince(start) * 2.1)
        return RadialGradient(colors: [Color(red: 1, green: 0.42, blue: 0.08).opacity(0.28 + 0.22 * p), .clear], center: .bottom, startRadius: 0, endRadius: size.width * (0.75 + 0.12 * p))
    }

    private func layer(_ front: Bool, _ size: CGSize, _ now: Date, _ e: Double) -> some View {
        PopcornLayer(world: world, front: front, start: start, stop: finale, now: now, origin: Double(place(size).poster.midY))
            .opacity(1 - Self.clamp((e - 0.2) / 0.7))
    }

    private func poster(_ width: CGFloat) -> some View {
        ZStack {
            Color(white: 0.15)
            if let i = art.image { Image(uiImage: i).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.7))
    }

    /// Moves the popcorn along with every frame, and lets the hand feel the first of it.
    private func popcorn(_ size: CGSize, _ now: Date) {
        guard hot else { return }
        world.popping = finale == nil
        world.posterThere = finale == nil
        world.advance(to: now, width: Double(size.width), height: Double(size.height), poster: place(size).poster)
        let events = world.takeEvents()
        guard finale == nil, events.popped + events.landed > 0 else { return }
        let fade = exp(-now.timeIntervalSince(start) * 0.3), strength = events.landed > 0 ? 0.7 : fade > 0.1 ? 0.6 * fade : 0
        if strength > 0 { DispatchQueue.main.async { Haptics.pop(strength) } }
    }

    // MARK: keys

    private func keys(_ size: CGSize) -> some View {
        let wide = size.width > size.height
        return VStack {
            HStack {
                Image(systemName: "xmark").font(.system(size: 17, weight: .bold)).foregroundStyle(.white).frame(width: 46, height: 46).glassKey(Circle())
                    .press("סגירה", close)
                Spacer()
            }
            .padding(.top, wide ? 22 : 62)
            Spacer()
            HStack(spacing: 10) {
                if trouble != nil {
                    small("ניסיון נוסף") { model.again() }
                    if !model.sources.isEmpty { small("מקורות", choose) }
                    small("פתיחה ב-Nuvio") { Handoff.shared.toPhone(model.match, episode: model.episode) }
                } else if !model.sources.isEmpty { small("בחירת מקור", choose) }
            }
            .environment(\.layoutDirection, .rightToLeft)
            .padding(.bottom, wide ? 20 : 46)
        }
        .padding(.horizontal, wide ? 64 : 20)
        .frame(width: size.width, height: size.height)
        .opacity(finale == nil ? 1 : 0)
    }

    private func small(_ title: String, _ action: @escaping () -> Void) -> some View {
        Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 18).frame(height: 44).glassKey(Capsule())
            .press(title, action)
    }
}
