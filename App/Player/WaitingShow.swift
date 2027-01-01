import SwiftUI

/// While a source is being found, corn is thrown into a pot that gets warm; now and then one pops out and stays on the floor. Once there is
/// something to play the pot jumps, all that lay on the floor flies up, and the rest pops after it. When the film is really there the poster grows once toward you and opens onto it.
struct WaitingShow: View {
    @ObservedObject var model: PlayerModel
    let choose: () -> Void
    let episodes: () -> Void
    let close: () -> Void
    let turn: () -> Void
    let gone: () -> Void
    @StateObject private var art = PosterArt()
    @State private var world = PopcornWorld()
    @State private var bag = WaitLook.now == .bag ? BagWorld() : nil          // the other look of the same wait
    @State private var start = Date()           // of the popping
    @State private var begun = Date()           // of the page
    @State private var luck = Int.random(in: 0..<5000)      // no two times are alike
    @State private var finale: Date?
    @State private var logo: UIImage?
    @State private var named = false

    private var trouble: String? { if case .trouble(let t) = model.stage { return t } else { return nil } }
    /// Popcorn pops only once there is something to play. Until then it only gets warm.
    private var hot: Bool { model.stage == .starting || model.stage == .on }
    private var line: String {
        if model.net == .weak, model.stage == .starting { return "האינטרנט חלש, זה ייקח עוד רגע…" }
        switch model.stage {
        case .looking: return "מחפש מקורות…"
        case .choosing: return "איזה מקור להפעיל?"
        case .starting: return model.way ?? (model.tried > 1 ? "מנסה מקור \(model.tried)…" : "מפעיל…")
        case .on: return "מתחיל! צפייה נעימה"
        case .trouble(let t): return t
        }
    }

    var body: some View {
        GeometryReader { g in
            if trouble != nil {
                ZStack {
                    Color.black
                    RadialGradient(colors: [Color(red: 0.75, green: 0.1, blue: 0.12).opacity(0.5), .clear], center: .init(x: 0.5, y: 0.38), startRadius: 10, endRadius: Pad.on ? 620 : 420)
                    NothingShow(model: model, poster: art.image, logo: logo, choose: choose, episodes: episodes)
                }
                .transition(.opacity)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
                    let _ = popcorn(g.size, timeline.date)
                    scene(g.size, timeline.date)
                }
                .transition(.opacity)
            }
            keys(g.size)
        }
        .animation(.easeInOut(duration: 0.35), value: trouble != nil)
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
        .onChange(of: trouble != nil) { _, bad in if bad { Buzz.shared.play(model.fault == .missing || model.fault == .torrents ? .landed : .failure) } }
        .onAppear {
            Buzz.shared.warm()
            if bag != nil { PopSound.shared.warm() }
            world.pot = true
            world.potLeft = 0.37            // the crank is only on the right
            world.simmering = true
            world.zoom = Pad.on ? 1.6 : 1
            // The source was chosen before this page came up.
            if hot { start = Date(); world.boil(); if bag == nil { Buzz.shared.play(.boil) } }
        }
        .onDisappear { PopSound.shared.rest() }
        .onChange(of: hot) { _, on in
            guard on else { world.simmering = true; return }
            start = Date()
            world.boil()
            if bag == nil { Buzz.shared.play(.boil) }
        }
        .task(id: model.stage == .on) {
            guard model.stage == .on else {
                if finale != nil { finale = nil; world.reset(); bag?.reset(); world.simmering = !hot; start = Date() }
                return
            }
            finale = Date()
            Expect.shared.drop(model.match, model.episode)
            if bag != nil { PopSound.shared.tear(in: BagWorld.strain) }
            Buzz.shared.play(bag == nil ? .finale(landing: model.moment == nil) : .burst(landing: model.moment == nil))
            do {
                try await Task.sleep(nanoseconds: bag == nil ? 850_000_000 : 1_030_000_000)
                turn()
                try await Task.sleep(nanoseconds: bag == nil ? 550_000_000 : 380_000_000)
            } catch { return }
            gone()
        }
    }

    // MARK: the scene

    private struct Place { let poster: CGRect, pot: CGRect; let text: CGFloat }

    /// Standing: the poster, the pot under it, and the words, all above the list of sources. Lying down the pot stands beside the poster.
    private func place(_ size: CGSize) -> Place {
        let wide = size.width > size.height
        let h = wide ? size.height * 0.5 : min(Pad.on ? 330 : 210, size.height * 0.24), w = h / 1.5, potWidth = (wide ? size.height * (Pad.on ? 0.48 : 0.57) : min(Pad.on ? 430 : 276, size.width * 0.7)) * (bag == nil ? 1 : 1.12)
        let potHeight = potWidth * (bag == nil ? 443.0 / 1100 : 0.522)
        let middle = size.width / 2, top = wide ? size.height * 0.1 : size.height * 0.09
        let poster = CGRect(x: wide ? middle - w - 26 : middle - w / 2, y: top, width: w, height: h)
        let pot = CGRect(x: wide ? middle + 26 : middle - potWidth / 2, y: wide ? poster.maxY - potHeight : poster.maxY + (bag == nil ? 62 : 40), width: potWidth, height: potHeight)
        return Place(poster: poster, pot: pot, text: pot.maxY + (wide ? 16 : 26))
    }

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    private func scene(_ size: CGSize, _ now: Date) -> some View {
        let p = place(size), e = finale.map { now.timeIntervalSince($0) } ?? -1
        // The bag bursts first, and the poster comes through what flies out of it.
        let e0 = bag == nil ? e : (e - 0.4) * 1.35
        let grow = e0 > 0 ? 1 - pow(1 - Self.clamp(e0 / 0.95), 3) : 0, leave = Self.clamp((e0 - 0.85) / 0.4)
        let big = min(Double(size.width) * 0.82, Double(size.height) * 0.8 / 1.5)
        let width = Double(p.poster.width) + (big - Double(p.poster.width)) * grow + big * 0.25 * leave
        let x = Double(p.poster.midX) + (Double(size.width) / 2 - Double(p.poster.midX)) * grow
        let y = Double(p.poster.midY) + (Double(size.height) / 2 - Double(p.poster.midY)) * grow
        let wide = size.width > size.height
        return ZStack {
            Color.black
            RadialGradient(colors: [Color(red: 0.75, green: 0.1, blue: 0.12).opacity(0.5), .clear], center: .init(x: 0.5, y: 0.3), startRadius: 10, endRadius: 380)
                .opacity(1 - Self.clamp(e0 / 0.8))
            if let bag, trouble == nil {
                warmth(p.pot, now).opacity(1 - Self.clamp(e0 / 0.4))
                BagView(world: bag, room: p.pot, now: now, e: e)
                BagCorn(world: bag, room: p.pot, e: e, front: false)
            } else if trouble == nil {
                warmth(p.pot, now).opacity(1 - Self.clamp(e / 0.4))
                pot("Pot", p.pot, now, e)
                corn(p, now).opacity(1 - Self.clamp(e / 0.3))
            }
            if bag == nil, trouble == nil { layer(false, size, now, e) }
            if bag == nil, trouble == nil { pot("PotFront", p.pot, now, e) }
            VStack(spacing: wide ? 6 : 12) {
                if let logo {
                    Image(uiImage: logo).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: Pad.on ? 440 : 310, maxHeight: Pad.on ? 130 : wide ? 56 : 100).accessibilityLabel(model.title)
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
            .frame(width: max(0, size.width - 56), height: Pad.on ? 260 : 190, alignment: .top)
            .position(x: size.width / 2, y: p.text + (Pad.on ? 130 : 95))
            .opacity(1 - Self.clamp(e / 0.25))
            poster(CGFloat(width))
                .rotation3DEffect(.degrees(e0 > 0 ? -16 * sin(Self.clamp(e0 / 0.95) * .pi) : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.35)
                .shadow(color: .black.opacity(0.6), radius: 30, y: 14)
                .position(x: CGFloat(x), y: CGFloat(y))
            if let bag, trouble == nil { BagCorn(world: bag, room: p.pot, e: e, front: true) } else if trouble == nil { layer(true, size, now, e) }
        }
        .opacity(1 - leave)
    }

    /// The heat under the pot, breathing.
    private func warmth(_ pot: CGRect, _ now: Date) -> some View {
        // A flash when it boils over.
        let flash = hot ? 1.4 * exp(-now.timeIntervalSince(start) * 3.2) : 0, p = 0.5 + 0.5 * sin(now.timeIntervalSince(begun) * (hot ? 5 : 2.1)) + flash
        return Rectangle()
            .fill(EllipticalGradient(colors: [Color(red: 1, green: 0.45, blue: 0.1).opacity(0.5 + 0.3 * p), Color(red: 1, green: 0.32, blue: 0.05).opacity(0.16), .clear], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
            .frame(width: pot.width * 1.6, height: pot.height * 1.3)
            .scaleEffect(1 + 0.5 * flash)
            .position(x: pot.midX, y: pot.maxY)
    }

    /// In two parts: what is in the pot stands between its back and its front. It trembles while it pops.
    private func pot(_ name: String, _ r: CGRect, _ now: Date, _ e: Double) -> some View {
        let t = now.timeIntervalSince(begun), shake = hot && e < 0 ? 1.0 : 0
        let since = now.timeIntervalSince(start), jump = hot && since < 0.34 ? 16 * sin(since / 0.34 * .pi) : 0
        return Image(name).resizable().frame(width: r.width, height: r.height)
            .rotationEffect(.degrees(shake * 0.7 * sin(t * 47)))
            .position(x: r.midX + shake * 0.8 * sin(t * 61), y: r.midY - jump)
            .opacity(1 - Self.clamp(e / 0.3))
            .allowsHitTesting(false)
    }

    private static let grains: [Image] = KernelArt.images.map { Image(uiImage: $0) }
    private static func chance(_ i: Int, _ salt: Double) -> Double { let v = sin(Double(i) * 12.9898 + salt * 78.233) * 43758.5453; return v - v.rounded(.down) }

    /// Handfuls are thrown in from the sides of the screen, never from under the poster. What lies in the pot hops as it gets warm.
    private func corn(_ p: Place, _ now: Date) -> some View {
        let t = now.timeIntervalSince(begun), stop = hot ? start.timeIntervalSince(begun) : .infinity
        return Canvas { ctx, size in
            let pictures = Self.grains.map { ctx.resolve($0) }
            func draw(_ i: Int, _ x: Double, _ y: Double, _ turn: Double, _ side: Double) {
                var c = ctx
                c.translateBy(x: x, y: y)
                c.rotate(by: .radians(turn))
                c.draw(pictures[i % pictures.count], in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
            }
            let side = Double(p.pot.width) * 0.075, rim = Double(p.pot.minY + p.pot.height * 0.085), half = Double(p.pot.width) * 0.29, middle = Double(p.pot.midX)
            // There is corn in the pot from the first moment. It rises as more comes, and gets lower as it pops.
            let full = (0.55 + 0.45 * Self.clamp(min(t, stop) / 4)) * (hot ? 1 - 0.7 * Self.clamp((t - stop) / 5) : 1)
            for i in 0..<51 {
                let place = Double(i % 17) / 16 * 2 - 1, row = Double(i / 17)
                let depth = (1 - full) * side * 2 + place * place * side * 0.5 - (2 - row) * side * 0.4
                // Each has its own moment to hop, more often as time goes by.
                let beat = 1.5 + 2.2 * Self.chance(i, 8), own = (t + 9 * Self.chance(i, 9)) / beat, at = (own - own.rounded(.down)) * beat / 0.42
                let hop = t > 0.8 && at < 1 ? 4 * at * (1 - at) * side * (0.5 + 1.1 * Self.chance(i + Int(own) * 51, 10)) : 0
                draw(i, middle + place * half + (Self.chance(i, 3) - 0.5) * side * 0.5, rim + side * 0.45 + depth + (Self.chance(i, 4) - 0.5) * side * 0.3 - hop, 6.28 * Self.chance(i, 5) + (hop > 0 ? 1.4 * at : 0), side)
            }
            // A handful from one side, then from the other. Lying down the poster stands on the left, so they all come from the right.
            let wide = size.width > size.height, high = Double(p.pot.minY) - Double(p.pot.width) * 0.62
            for n in 0..<60 {
                let u = n + luck
                let at = 0.1 + Double(n) * (n < 5 ? 0.62 : 1.25) - (n < 5 ? 0 : 3.15) + (n == 0 ? 0 : 0.35 * Self.chance(u, 11))
                if at - 0.35 > t || at > stop { break }
                let right = wide || (n + luck) % 2 == 1
                // Once four of them, once ten; a small throw is lower and slower.
                let many = 4 + Int(7 * Self.chance(u, 12)), throwing = 0.74 + 0.16 * Self.chance(u, 13), aim = 30 * (Self.chance(u, 14) - 0.5)
                for k in 0..<many {
                    let i = u * 11 + k, s = (t - at - 0.03 * Double(k) - 0.07 * Self.chance(i, 1)) / throwing
                    guard s > 0, s < 1 else { continue }
                    let from = right ? Double(size.width) + 24 : -24, to = middle + (right ? 1 : -1) * half * (0.5 + 0.45 * Self.chance(i, 2))
                    let y0 = high + aim + 46 * (Self.chance(i, 6) - 0.5), up = 34.0, y1 = rim + side * 0.6
                    draw(i, from + (to - from) * s, y0 - up * s + (y1 - y0 + up) * s * s, 6.28 * Self.chance(i, 7) + (right ? -5 : 5) * s, side)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func layer(_ front: Bool, _ size: CGSize, _ now: Date, _ e: Double) -> some View {
        PopcornLayer(world: world, front: front, start: hot ? start : .distantFuture, stop: finale, now: now, origin: Double(place(size).pot.midY))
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
        .shadow(color: Color(red: 0.6, green: 0.2, blue: 1).opacity(0.55), radius: 18, x: 5)      // the purple light of the pot and the corn
    }

    /// Moves the popcorn along with every frame, and lets the hand feel the first of it.
    private func popcorn(_ size: CGSize, _ now: Date) {
        guard trouble == nil else { return }
        if let bag {
            if let p = bag.advance(now, hot: hot, e: finale.map { now.timeIntervalSince($0) } ?? -1) {
                DispatchQueue.main.async { Buzz.shared.play(.pop(0.2 + 0.45 * p.strong)); PopSound.shared.pop(p.strong, p.x * 0.6) }
            }
            return
        }
        world.popping = finale == nil
        world.posterThere = finale == nil
        world.advance(to: now, width: Double(size.width), height: Double(size.height), poster: place(size).pot)
        let events = world.takeEvents()
        guard finale == nil, events.popped + events.landed > 0 else { return }
        let fade = exp(-now.timeIntervalSince(start) * 0.3), strength = !hot ? 0.4 : fade > 0.1 ? 0.25 + 0.5 * fade : 0, landed = events.landed > 0
        // Strong at first and then less and less, until only those that fall on something are felt.
        if landed || strength > 0 { DispatchQueue.main.async { Buzz.shared.play(landed ? .landed : .pop(strength)) } }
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
            // Lying down the words reach the bottom, so the way to the sources is in the corner.
            HStack(spacing: 10) {
                if trouble == nil, !model.sources.isEmpty { small("בחירת מקור", choose) }
                if wide, trouble == nil { Spacer(minLength: 0) }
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
