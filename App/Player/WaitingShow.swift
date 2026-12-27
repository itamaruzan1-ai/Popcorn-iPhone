import SwiftUI

/// While a source is being found, corn is poured into a pot that gets warm. Once there is something to play it pops: out of the pot and all
/// over the bottom of the screen. When the film is really there the poster grows once toward you and opens onto it.
struct WaitingShow: View {
    @ObservedObject var model: PlayerModel
    let choose: () -> Void
    let close: () -> Void
    let turn: () -> Void
    let gone: () -> Void
    @StateObject private var art = PosterArt()
    @State private var world = PopcornWorld()
    @State private var start = Date()           // of the popping
    @State private var begun = Date()           // of the page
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

    private struct Place { let poster: CGRect, pot: CGRect; let text: CGFloat }

    /// Standing: the poster, the pot under it, and the words, all above the list of sources. Lying down the pot stands beside the poster.
    private func place(_ size: CGSize) -> Place {
        let wide = size.width > size.height
        let h = wide ? size.height * 0.5 : min(210, size.height * 0.24), w = h / 1.5, potWidth = wide ? size.height * 0.5 : min(236, size.width * 0.6), potHeight = potWidth * 680 / 1464
        let middle = size.width / 2, top = wide ? size.height * 0.1 : size.height * 0.09
        let poster = CGRect(x: wide ? middle - w - 26 : middle - w / 2, y: top, width: w, height: h)
        let pot = CGRect(x: wide ? middle + 26 : middle - potWidth / 2, y: wide ? poster.maxY - potHeight : poster.maxY + 30, width: potWidth, height: potHeight)
        return Place(poster: poster, pot: pot, text: pot.maxY + (wide ? 16 : 26))
    }

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    private func scene(_ size: CGSize, _ now: Date) -> some View {
        let p = place(size), e = finale.map { now.timeIntervalSince($0) } ?? -1
        let grow = e > 0 ? 1 - pow(1 - Self.clamp(e / 0.95), 3) : 0, leave = Self.clamp((e - 0.85) / 0.4)
        let big = min(Double(size.width) * 0.82, Double(size.height) * 0.8 / 1.5)
        let width = Double(p.poster.width) + (big - Double(p.poster.width)) * grow + big * 0.25 * leave
        let x = Double(p.poster.midX) + (Double(size.width) / 2 - Double(p.poster.midX)) * grow
        let y = Double(p.poster.midY) + (Double(size.height) / 2 - Double(p.poster.midY)) * grow
        let wide = size.width > size.height
        return ZStack {
            Color.black
            RadialGradient(colors: [Color(red: 0.75, green: 0.1, blue: 0.12).opacity(0.5), .clear], center: .init(x: 0.5, y: 0.3), startRadius: 10, endRadius: 380)
                .opacity(1 - Self.clamp(e / 0.8))
            if trouble == nil {
                warmth(p.pot, now).opacity(1 - Self.clamp(e / 0.4))
                pot("Pot", p.pot, now, e)
                corn(p, now).opacity(1 - Self.clamp(e / 0.3))
            }
            if hot { layer(false, size, now, e) }
            if trouble == nil { pot("PotFront", p.pot, now, e) }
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
                .position(x: CGFloat(x), y: CGFloat(y))
            if hot { layer(true, size, now, e) }
        }
        .opacity(1 - leave)
    }

    /// The heat under the pot, breathing.
    private func warmth(_ pot: CGRect, _ now: Date) -> some View {
        let p = 0.5 + 0.5 * sin(now.timeIntervalSince(begun) * (hot ? 5 : 2.1))
        return Ellipse()
            .fill(RadialGradient(colors: [Color(red: 1, green: 0.45, blue: 0.1).opacity(0.55 + 0.3 * p), Color(red: 1, green: 0.3, blue: 0.05).opacity(0.18), .clear], center: .center, startRadius: 0, endRadius: pot.width * 0.62))
            .frame(width: pot.width * 1.3, height: pot.height * 0.9)
            .position(x: pot.midX, y: pot.maxY)
    }

    /// In two parts: what is in the pot stands between its back and its front. It trembles while it pops.
    private func pot(_ name: String, _ r: CGRect, _ now: Date, _ e: Double) -> some View {
        let t = now.timeIntervalSince(begun), shake = hot && e < 0 ? 1.0 : 0
        return Image(name).resizable().frame(width: r.width, height: r.height)
            .rotationEffect(.degrees(shake * 0.7 * sin(t * 47)))
            .position(x: r.midX + shake * 0.8 * sin(t * 61), y: r.midY)
            .opacity(1 - Self.clamp(e / 0.3))
            .allowsHitTesting(false)
    }

    private static let grains: [Image] = (1...4).map { Image("Corn\($0)") }
    private static func chance(_ i: Int, _ salt: Double) -> Double { let v = sin(Double(i) * 12.9898 + salt * 78.233) * 43758.5453; return v - v.rounded(.down) }

    /// The corn that comes down, out from behind the poster or from above, and what already lies in the pot.
    private func corn(_ p: Place, _ now: Date) -> some View {
        let t = now.timeIntervalSince(begun), stop = hot ? start.timeIntervalSince(begun) : .infinity
        return Canvas { ctx, size in
            let pictures = Self.grains.map { ctx.resolve($0) }
            func draw(_ i: Int, _ x: Double, _ y: Double, _ turn: Double, _ side: Double) {
                var c = ctx
                c.translateBy(x: x, y: y)
                c.rotate(by: .radians(turn))
                c.draw(pictures[i % 4], in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
            }
            let side = Double(p.pot.width) * 0.085, rim = Double(p.pot.minY + p.pot.height * 0.085), half = Double(p.pot.width) * 0.28
            // The heap in the pot grows while it is poured, and gets lower as it pops.
            let full = Self.clamp(min(t, stop) / 5) * (hot ? 1 - 0.7 * Self.clamp((t - stop) / 5) : 1)
            for i in 0..<34 {
                let place = Double(i % 17) / 16 * 2 - 1, back = i < 17
                let depth = (1 - full) * side * 2.6 + place * place * side * 0.55 - (back ? side * 0.42 : 0)
                draw(i, Double(p.pot.midX) + place * half + (Self.chance(i, 3) - 0.5) * side * 0.5, rim + side * 0.35 + depth + (Self.chance(i, 4) - 0.5) * side * 0.3, 6.28 * Self.chance(i, 5), side)
            }
            // A handful at first, then one here and there.
            let wide = size.width > size.height, from = wide ? -20 : Double(p.poster.maxY) - 26, gravity = 1500.0
            let fall = (2 * (rim + side - from) / gravity).squareRoot()
            for i in 0..<400 {
                let at = i < 70 ? 0.25 + Double(i) * 0.075 : 5.5 + Double(i - 70) * 0.55, s = t - at - 0.05 * Self.chance(i, 1)
                if at > t || at > stop { break }
                guard s > 0, s < fall else { continue }
                let x = Double(p.pot.midX) + (Self.chance(i, 2) - 0.5) * half * 1.5 * (0.5 + 0.5 * s / fall)
                draw(i, x, from + gravity * s * s / 2, 6.28 * Self.chance(i, 6) + (Self.chance(i, 7) - 0.5) * 14 * s, side)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func layer(_ front: Bool, _ size: CGSize, _ now: Date, _ e: Double) -> some View {
        PopcornLayer(world: world, front: front, start: start, stop: finale, now: now, origin: Double(place(size).pot.midY))
            .opacity(1 - Self.clamp((e - 0.2) / 0.7))
    }

    private func poster(_ width: CGFloat) -> some View {
        ZStack {
            Color(white: 0.15)
            if let i = art.image { Image(uiImage: i).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { frame(width) }
    }

    /// Of the same make as the pot: a rim of polished steel, warm on one side and purple on the other, over red enamel.
    private func frame(_ width: CGFloat) -> some View {
        let k = max(1, width / 150)
        let steel = LinearGradient(stops: [.init(color: Color(red: 1, green: 0.84, blue: 0.62), location: 0), .init(color: .white, location: 0.14), .init(color: Color(white: 0.5), location: 0.34),
                                           .init(color: Color(white: 0.92), location: 0.5), .init(color: Color(white: 0.32), location: 0.7), .init(color: Color(red: 0.93, green: 0.72, blue: 1), location: 0.88),
                                           .init(color: Color(red: 0.72, green: 0.3, blue: 1), location: 1)], startPoint: .topLeading, endPoint: .bottomTrailing)
        let red = LinearGradient(colors: [Color(red: 0.95, green: 0.05, blue: 0.08), Color(red: 0.5, green: 0, blue: 0.03)], startPoint: .topLeading, endPoint: .bottomTrailing)
        return ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(red, lineWidth: 6.5 * k)
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(steel, lineWidth: 3 * k)
        }
        .padding(-4 * k)
        .shadow(color: Color(red: 0.6, green: 0.2, blue: 1).opacity(0.45), radius: 16, x: 6)
    }

    /// Moves the popcorn along with every frame, and lets the hand feel the first of it.
    private func popcorn(_ size: CGSize, _ now: Date) {
        guard hot else { return }
        world.popping = finale == nil
        world.posterThere = finale == nil
        world.advance(to: now, width: Double(size.width), height: Double(size.height), poster: place(size).pot)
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
