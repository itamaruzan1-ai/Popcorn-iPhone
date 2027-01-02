import SwiftUI

/// How the first page opens: one picture over the whole screen, or the turning cards.
enum HomeLook: String, CaseIterable, Identifiable {
    case full, cards
    static let key = "homeLook"
    var id: String { rawValue }
    var title: String { self == .full ? (MainActor.assumeIsolated { Pad.on } ? "תמונה גדולה" : "מסך מלא") : "כרטיסים" }
}

/// The pictures of the opening: a poster with no words on it, and the logo in Hebrew over it. Kept, so that tomorrow it stands there at once.
@MainActor
final class HeroArt: ObservableObject {
    static let shared = HeroArt()
    struct Art: Codable, Equatable {
        var clean: String?      // a poster without words
        var wide: String?       // a scene without words
        var logo: Bool          // there is one in Hebrew
        var at: Date
    }
    @Published private(set) var arts: [String: Art]
    private var asking = Set<String>()

    init() { arts = UserDefaults.standard.data(forKey: "heroArt").flatMap { try? JSONDecoder().decode([String: Art].self, from: $0) } ?? [:] }

    func ask(_ m: MediaMatch) async {
        if let a = arts[m.id], Date().timeIntervalSince(a.at) < 5 * 86400 { return await Turn.shared.learn(m) }
        guard let id = m.tmdb, asking.insert(m.id).inserted else { return }
        defer { asking.remove(m.id) }
        guard let d = await TMDB.get("/\(m.type == "series" ? "tv" : "movie")/\(id)/images?include_image_language=he,en,null") else { return }
        func plain(_ k: String) -> String? {
            (d[k] as? [[String: Any]] ?? []).first { $0["iso_639_1"] is NSNull || $0["iso_639_1"] == nil }?["file_path"] as? String
        }
        let logo = TitleLogo.pick(d)
        TitleLogo.remember(logo, for: m)
        Turn.shared.note(m.id, d)
        arts[m.id] = Art(clean: plain("posters"), wide: plain("backdrops"), logo: logo != nil, at: Date())
        if arts.count > 160 { for k in arts.sorted(by: { $0.value.at < $1.value.at }).prefix(20).map(\.key) { arts[k] = nil } }
        if let j = try? JSONEncoder().encode(arts) { UserDefaults.standard.set(j, forKey: "heroArt") }
    }

    /// `words`: the picture has the name of the film on it already, so nothing is written over it.
    func picture(_ c: Candidate, across: Bool) -> (url: URL?, words: Bool) {
        func u(_ p: String) -> URL? { URL(string: "https://image.tmdb.org/t/p/w780\(p)") }
        let a = arts[c.id]
        if across, let p = Turn.shared.wide(c.id) ?? a?.wide ?? c.backdrop { return (u(p), false) }
        if let p = Turn.shared.clean(c.id) ?? a?.clean { return (u(p), false) }
        if a == nil { return (nil, false) }                 // in a moment it is known
        if let p = a?.wide ?? c.backdrop { return (u(p), false) }
        return (Poster.sized(c.match.poster, 780), true)
    }
}

/// The leaders of today, each over the whole screen. A tap on the picture opens the page of the film.
struct Hero: View {
    let items: [Candidate]
    @Binding var front: String?
    let above: CGFloat              // how far up the screen goes from here: the clock and the keys of the page
    let size: CGSize
    let open: (MediaMatch, String) -> Void
    let play: (MediaMatch) -> Void
    var within = "היום"            // what it is the leader of
    var rest: CGFloat = 0           // where its top stands on the screen

    @ObservedObject private var art = HeroArt.shared
    @ObservedObject private var taste = Taste.shared
    @ObservedObject private var center = PlayerCenter.shared
    @Environment(\.flyingSpot) private var flying
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken
    @State private var touched = Date.distantPast
    @State private var held = false
    @State private var seen = true

    /// On the iPad it is a wide card with room around it, and the words stand at its side.
    private var card: Bool { Pad.on }
    private var width: CGFloat { card ? size.width - 40 : size.width }
    private var across: Bool { card || size.width > height * 0.95 }
    private var height: CGFloat { card ? min(max(400, width * 0.47), max(400, size.height * 0.68)) : max(420, (size.height + above) * 0.74) }
    private var now: Candidate? { items.first { $0.id == front } ?? items.first }
    private var place: Int { items.firstIndex { $0.id == now?.id } ?? 0 }
    private var turns: Bool { seen && !held && !still && !spoken && flying == nil && phase == .active && center.request == nil && !center.settings && items.count > 1 }

    var body: some View {
        ZStack(alignment: .bottom) {
            if items.isEmpty { Shimmer(corner: 0) } else { pictures }
            // Dark at the top for the clock, and down to the color of the page at the foot.
            VStack(spacing: 0) {
                if !card { LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom).frame(height: above + 40) }
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
            if let now { if card { side(now) } else { details(now) } }
        }
        .frame(height: height)
        // Only the foot fades into the page, under the keys and not over them.
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                if !card { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 26) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: card ? 20 : 0, style: .continuous))
        .overlay { if card { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.14)) } }
        .padding(.horizontal, card ? 20 : 0)
        // Pulled down it grows, and leaves no gap over it.
        .visualEffect { [card, rest] c, p in
            let y = card ? 0 : max(0, p.frame(in: .global).minY - rest)
            return c.scaleEffect(1 + y / max(1, p.size.height), anchor: .bottom)
        }
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY > 260 } action: { seen = $0 }
        .padding(.top, card ? 0 : -above)
        .onChange(of: front) { old, new in if old != nil, new != nil, Date().timeIntervalSince(touched) < 2 { Haptics.tick() } }
        .task(id: items.map(\.id)) {
            for c in items { await art.ask(c.match); if Task.isCancelled { return } }
        }
        .task(id: items.map(\.id)) { await Novelty.shared.look(items.map(\.match)) }
        .task(id: "\(now?.id ?? "")|\(turns)") {
            guard turns else { return }
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            // Whoever just touched it is still looking.
            while !Task.isCancelled, Date().timeIntervalSince(touched) < 12 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            guard !Task.isCancelled else { return }
            let next = items[(place + 1) % items.count]
            // The next one is there before it comes in.
            await art.ask(next.match)
            if let u = art.picture(next, across: across).url { _ = await Pictures.shared.load(u) }
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.8)) { front = next.id }
        }
    }

    private var pictures: some View {
        ScrollView(.horizontal) {
            // From the left with the order reversed, so the first is on the right.
            LazyHStack(spacing: 0) {
                ForEach(items.reversed()) { c in
                    HeroPicture(candidate: c, across: across, front: c.id == now?.id)
                        .frame(width: width, height: height)
                        // It goes slower than the page: the picture is deeper than what is written on it.
                        .visualEffect { [card, rest] v, p in v.offset(x: -p.frame(in: .scrollView(axis: .horizontal)).minX * 0.25, y: card ? 0 : max(0, rest - p.frame(in: .global).minY) * 0.3) }
                        .frame(width: width, height: height)
                        .clipped()
                        .contentShape(Rectangle())
                        .onTapGesture { open(c.match, "hero" + c.id) }
                        .contextMenu { LessKey(match: c.match) }
                        .accessibilityElement()
                        .accessibilityLabel("מקום \((items.firstIndex(of: c) ?? 0) + 1), \(c.match.title)")
                        .accessibilityAddTraits(.isButton)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $front, anchor: .center)
        .defaultScrollAnchor(.trailing)
        .scrollIndicators(.hidden)
        .onScrollPhaseChange { _, p in
            held = p == .interacting || p == .tracking
            if held { touched = Date() }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    /// The card of the iPad: the name, what it is and the keys, at the side where one begins to read.
    private func side(_ c: Candidate) -> some View {
        let m = c.match, saved = taste.vote(for: m) == .want
        return HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HeroName(match: m, hidden: false, side: true)
                    HStack(spacing: 8) {
                        Text("מקום \(place + 1) \(within)").fontWeight(.bold)
                        if c.votes > 20 { Label(String(format: "%.1f", c.rating), systemImage: "star.fill").labelStyle(TightLabel()).foregroundStyle(.yellow) }
                        Text([m.year, Taste.genreLine(c)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    }
                    .font(.system(size: 15, weight: .medium))
                    NewsLine(match: m)
                    if let o = m.overview, !o.isEmpty {
                        Text(o).font(.system(size: 15)).foregroundStyle(.white.opacity(0.85)).lineLimit(2).multilineTextAlignment(.leading)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 5, y: 1)
                .frame(maxWidth: 470, alignment: .leading)
                .id(c.id)
                .transition(.opacity)
                .allowsHitTesting(false)
                HStack(spacing: 10) {
                    PlayKey(match: m, play: { play(m) }) {
                        Label(m.type == "series" ? "הפעלת הסדרה" : "הפעלת הסרט", systemImage: "play.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.black)
                            .frame(width: 200, height: 48).background(Capsule().fill(.white))
                    }
                    Button {
                        Haptics.tick()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { taste.set(saved ? nil : .want, for: m) }
                    } label: {
                        Label("הרשימה שלי", systemImage: saved ? "checkmark" : "plus").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace)).frame(width: 160, height: 48).glassKey(Capsule())
                    }
                    .buttonStyle(TileStyle())
                    .accessibilityLabel(saved ? "הסרה מהרשימה" : "שמירה לרשימה")
                    MoreKey(match: m, size: 48)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { i in
                    Capsule().fill(.white.opacity(i == place ? 1 : 0.35)).frame(width: i == place ? 18 : 6, height: 6)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background {
            ZStack {
                LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.72), location: 1)], startPoint: UnitPoint(x: 0, y: 0.5), endPoint: UnitPoint(x: 1, y: 0.5))
                LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black.opacity(0.55), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: 0.35), value: c.id)
    }

    private func details(_ c: Candidate) -> some View {
        let m = c.match, saved = taste.vote(for: m) == .want
        return VStack(spacing: 12) {
            VStack(spacing: 8) {
                Text("מקום \(place + 1) \(within)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(.black.opacity(0.45)))
                HeroName(match: m, hidden: art.picture(c, across: across).words)
                HStack(spacing: 7) {
                    if c.votes > 20 { Label(String(format: "%.1f", c.rating), systemImage: "star.fill").labelStyle(TightLabel()).foregroundStyle(.yellow) }
                    Text([m.year, Taste.genreLine(c)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.white.opacity(0.8)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.system(size: 14, weight: .medium))
                NewsLine(match: m)
                if let o = m.overview, !o.isEmpty {
                    Text(o).font(.system(size: 14)).foregroundStyle(.white.opacity(0.85)).lineLimit(2).multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                }
            }
            .shadow(color: .black.opacity(0.6), radius: 5, y: 1)
            .id(c.id)
            .transition(.opacity)
            .allowsHitTesting(false)            // a tap on the words is a tap on the picture
            HStack(spacing: 10) {
                PlayKey(match: m, play: { play(m) }) {
                    Label("הפעלה", systemImage: "play.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 30).frame(height: 50).background(Capsule().fill(.white))
                }
                MoreKey(match: m, size: 50)
                Button {
                    Haptics.tick()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { taste.set(saved ? nil : .want, for: m) }
                } label: {
                    Image(systemName: saved ? "bookmark.fill" : "bookmark").font(.system(size: 18, weight: .semibold)).foregroundStyle(saved ? .green : .white)
                        .contentTransition(.symbolEffect(.replace)).frame(width: 50, height: 50).glassKey(Circle())
                }
                .buttonStyle(TileStyle())
                .accessibilityLabel(saved ? "הסרה מהרשימה" : "שמירה לרשימה")
            }
            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { i in
                    Capsule().fill(.white.opacity(i == place ? 1 : 0.35)).frame(width: i == place ? 18 : 6, height: 6)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 26)
        .padding(.top, 90)
        .padding(.bottom, 30)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.55), location: 0.45), .init(color: .black.opacity(0.88), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: 0.35), value: c.id)
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: 4) { configuration.icon; configuration.title } }
}

private struct HeroPicture: View {
    let candidate: Candidate
    let across: Bool
    let front: Bool
    @ObservedObject private var art = HeroArt.shared
    @State private var sharp: (from: URL, image: UIImage)?

    var body: some View {
        let u = art.picture(candidate, across: across).url
        Color(white: 0.08)
            .overlay {
                if let s = sharp, s.from == u { Image(uiImage: s.image).resizable().aspectRatio(contentMode: .fill).transition(.opacity) } else if let u { Poster(url: u, bare: true) }
            }
            .clipped()
            // The one in front is made as sharp as the screen, once it stands there.
            .task(id: "\(u?.absoluteString ?? "")|\(front)") {
                guard front, let u, sharp?.from != u, let big = Poster.sized(u, 1280) else { return }
                _ = await Pictures.shared.load(u)
                guard !Task.isCancelled, let i = await Pictures.shared.load(big), !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.3)) { sharp = (u, i) }
            }
            .task(id: candidate.id) { await art.ask(candidate.match) }
    }
}

/// The logo in Hebrew, or the name in large letters.
private struct HeroName: View {
    let match: MediaMatch
    let hidden: Bool
    var side = false
    @ObservedObject private var art = HeroArt.shared
    @State private var logo: UIImage?

    var body: some View {
        ZStack(alignment: side ? .bottomLeading : .center) {
            if let logo, !hidden {
                Image(uiImage: logo).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: side ? 400 : Pad.on ? 460 : 290, maxHeight: side ? 140 : Pad.on ? 170 : 108, alignment: side ? .bottomLeading : .center).transition(.opacity)
            } else if hidden || art.arts[match.id]?.logo == false {
                Text(match.title).font(.system(size: hidden ? 22 : 34, weight: .heavy)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(side ? .leading : .center)
            }
        }
        .accessibilityLabel(match.title)
        .task(id: "\(match.id)|\(art.arts[match.id] == nil)") {
            guard art.arts[match.id]?.logo == true else { return }
            let i = await TitleLogo.image(for: match)
            withAnimation(.easeOut(duration: 0.25)) { logo = i }
        }
    }
}
