import SwiftUI

// The special shelves of the first page: one that plays trailers, one of tall pictures, and one of single episodes.

/// A large picture that turns into a trailer, and under it the titles to choose from.
struct TrailerShelf: View {
    let id: String
    let title: String
    let items: [WideRow.Item]
    let open: (MediaMatch, String) -> Void
    let play: (MediaMatch) -> Void
    @Environment(\.flyingSpot) private var flying
    @ObservedObject private var novelty = Novelty.shared
    @State private var front: String?
    @State private var seen = false

    private var now: WideRow.Item? { items.first { $0.id == front } ?? items.first }
    private static let card = CGSize(width: Pad.size(150), height: Pad.size(84))
    private static func wide(_ id: String) -> URL? { Turn.shared.wide(id).flatMap { URL(string: "https://image.tmdb.org/t/p/w780\($0)") } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold()).padding(.horizontal, 20)
            if Pad.on { wide } else if let now {
                stage
                about(now).padding(.horizontal, 20)
            }
            if !Pad.on { strip }
        }
        .task(id: items.map(\.id)) { for i in items.prefix(12) { await novelty.ask(i.match); await Turn.shared.learn(i.match); if Task.isCancelled { return } } }
    }

    /// The large picture is moved with the finger too, and the cards under it go along.
    private var stage: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items.reversed()) { i in
                    scene(i)
                        .containerRelativeFrame(.horizontal)
                        .clipped()
                        .contentShape(Rectangle())
                        .onTapGesture { open(i.match, id + i.id) }
                        .environment(\.layoutDirection, .rightToLeft)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: follow(0), anchor: .center)
        .defaultScrollAnchor(.trailing)
        .scrollIndicators(.hidden)
        .onScrollPhaseChange { _, p in hands[0] = p == .tracking || p == .interacting || p == .decelerating }
        .environment(\.layoutDirection, .leftToRight)
        .aspectRatio(16 / 9, contentMode: .fit)
        .onGeometryChange(for: Bool.self) { g in
            let f = g.frame(in: .global), h = UIScreen.main.bounds.height
            return f.minY > 20 && f.maxY < h - 40
        } action: { seen = $0 }
    }

    /// Two rows show the same place. Only the one under the finger says where it is; the other follows.
    @State private var hands = [false, false]
    private func follow(_ row: Int) -> Binding<String?> {
        Binding(get: { front }, set: { v in
            guard hands[row], let v, v != front else { return }
            withAnimation(.easeInOut(duration: 0.3)) { front = v }
        })
    }

    /// On the iPad the trailer plays inside a card of the row. When it is over the next card comes to its place.
    private var wide: some View {
        GeometryReader { g in
            let w = min(560, max(360, (g.size.width - 54) / 2.15))
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(items.reversed()) { i in
                        VStack(spacing: 0) {
                            scene(i).frame(width: w, height: w * 9 / 16).clipped()
                            foot(i).frame(width: w, height: 84)
                        }
                        .background(Color(white: 0.11))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.1)) }
                        .contentShape(Rectangle())
                        .spot(id + i.id)
                        .onTapGesture { open(i.match, id + i.id) }
                        .contextMenu {
                            Button { play(i.match) } label: { Label("הפעלה", systemImage: "play.fill") }
                            LessKey(match: i.match)
                        }
                        .environment(\.layoutDirection, .rightToLeft)
                        .accessibilityElement(children: .contain)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.leading, max(0, g.size.width - w - 20), for: .scrollContent)
            .contentMargins(.trailing, 20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $front, anchor: .trailing)
            .defaultScrollAnchor(.trailing)
            .scrollIndicators(.hidden)
            .environment(\.layoutDirection, .leftToRight)
            .onGeometryChange(for: Bool.self) { g in
                let f = g.frame(in: .global), h = UIScreen.main.bounds.height
                return f.minY > 20 && f.minY + w * 9 / 16 < h - 20
            } action: { seen = $0 }
            .onAppear { high = w * 9 / 16 + 84 }
            .onChange(of: w) { _, w in high = w * 9 / 16 + 84 }
        }
        .frame(height: high)
    }
    @State private var high: CGFloat = 380

    @ViewBuilder private func scene(_ i: WideRow.Item) -> some View {
        let picture = Self.wide(i.id) ?? novelty.news[i.id]?.backdrop
        if i.id == now?.id {
            TeaserStage(match: i.match, picture: picture, live: seen && flying == nil) { next(after: i.id) }
        } else {
            Color(white: 0.13)
                .overlay { Poster(url: picture ?? i.match.poster, points: 500) }
                .overlay { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom) }
                .overlay(alignment: .bottomLeading) { NameArt(match: i.match, size: CGSize(width: 210, height: 80), words: 24).environment(\.layoutDirection, .leftToRight).padding(16) }
        }
    }

    private func foot(_ i: WideRow.Item) -> some View {
        HStack(spacing: 12) {
            Poster(url: i.match.poster, points: 46).frame(width: 46, height: 68).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(i.match.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Image(systemName: "chevron.forward").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                }
                Text([i.line, i.match.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { play(i.match) } label: {
                Image(systemName: "play.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(.black).frame(width: 44, height: 44).background(Circle().fill(.white))
            }
            .buttonStyle(TileStyle())
            .accessibilityLabel("הפעלת \(i.match.title)")
        }
        .padding(.horizontal, 10)
    }

    private func next(after id: String) {
        guard let n = items.firstIndex(where: { $0.id == id }), items.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.5)) { front = items[(n + 1) % items.count].id }
    }

    private func about(_ i: WideRow.Item) -> some View {
        HStack(spacing: 12) {
            Button { open(i.match, id + i.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(i.match.title).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        Image(systemName: "chevron.forward").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                    }
                    Text([i.line, i.match.year ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            Button { play(i.match) } label: {
                Image(systemName: "play.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.black).frame(width: 44, height: 44).background(Circle().fill(.white))
            }
            .buttonStyle(TileStyle())
            .accessibilityLabel("הפעלת \(i.match.title)")
        }
        .animation(.easeInOut(duration: 0.25), value: i.id)
    }

    /// The one at the edge is the one above. From the left with the order reversed, so the first is on the right.
    private var strip: some View {
        GeometryReader { g in
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(items.reversed()) { i in card(i) }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.leading, max(0, g.size.width - Self.card.width - 20), for: .scrollContent)
            .contentMargins(.trailing, 20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: follow(1), anchor: .center)
            .onScrollPhaseChange { _, p in hands[1] = p == .tracking || p == .interacting || p == .decelerating }
            .defaultScrollAnchor(.trailing)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .environment(\.layoutDirection, .leftToRight)
        }
        .frame(height: Self.card.height + 6)
        .onChange(of: front) { old, new in if old != nil, new != nil { Haptics.tick() } }
    }

    private func card(_ i: WideRow.Item) -> some View {
        let on = i.id == now?.id
        return Button {
            if on { open(i.match, id + i.id) } else { withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { front = i.id } }
        } label: {
            Color(white: 0.13)
                .frame(width: Self.card.width, height: Self.card.height)
                .overlay { Poster(url: Self.wide(i.id) ?? novelty.news[i.id]?.backdrop ?? i.match.poster, points: Self.card.width) }
                .overlay { LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom) }
                .overlay(alignment: .bottomTrailing) { NameArt(match: i.match, size: CGSize(width: 92, height: 32), words: 12.5).padding(8) }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(on ? 1 : 0), lineWidth: 2.5) }
                .spot(id + i.id)
                .animation(.easeOut(duration: 0.2), value: on)
        }
        .buttonStyle(TileStyle())
        .contextMenu {
            Button { play(i.match) } label: { Label("הפעלה", systemImage: "play.fill") }
            LessKey(match: i.match)
        }
        .accessibilityLabel(i.match.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The logo of a title in Hebrew, or its name.
struct NameArt: View {
    let match: MediaMatch
    let size: CGSize
    let words: CGFloat
    var middle = false
    @State private var logo: UIImage?
    @State private var asked = false

    var body: some View {
        ZStack {
            if let logo { Image(uiImage: logo).resizable().aspectRatio(contentMode: .fit).transition(.opacity) }
            else if asked {
                Text(match.title).font(.system(size: words, weight: .heavy)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(middle ? .center : .leading)
                    .environment(\.layoutDirection, .rightToLeft)
            }
        }
        .frame(maxWidth: size.width, maxHeight: size.height, alignment: middle ? .bottom : .bottomTrailing)
        .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
        .task(id: match.id) {
            let i = await TitleLogo.image(for: match)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { logo = i; asked = true }
        }
    }
}

/// Tall pictures without words, each with its logo: for the few that deserve the place.
struct TallRow: View {
    let id: String
    let title: String
    var symbol: String?
    let items: [MediaMatch]
    let open: (MediaMatch, String) -> Void
    let play: (MediaMatch) -> Void

    static let size = CGSize(width: Pad.size(168), height: Pad.size(286))

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let symbol { Image(systemName: symbol).font(.title3) }
                Text(title).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(items) { m in
                        TallCard(match: m, spot: id + m.id, open: { open(m, id + m.id) }, play: { play(m) })
                            .scrollTransition(axis: .horizontal) { v, phase in
                                v.scaleEffect(phase.isIdentity ? 1 : 0.94).opacity(phase.isIdentity ? 1 : 0.6)
                            }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .frame(height: Self.size.height)
        }
    }
}

private struct TallCard: View {
    let match: MediaMatch
    let spot: String
    let open: () -> Void
    let play: () -> Void
    @ObservedObject private var art = HeroArt.shared
    @ObservedObject private var novelty = Novelty.shared

    var body: some View {
        // Where there is none without words, the poster itself, and then nothing is written over it.
        let a = art.arts[match.id], clean = (Turn.shared.clean(match.id) ?? a?.clean).flatMap { URL(string: "https://image.tmdb.org/t/p/w780\($0)") }
        Button(action: open) {
            Color(white: 0.13)
                .frame(width: TallRow.size.width, height: TallRow.size.height)
                .overlay { if a != nil { Poster(url: clean ?? Poster.sized(match.poster, 780), bare: true) } }
                .overlay(alignment: .bottom) {
                    if clean != nil {
                        LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).frame(height: TallRow.size.height * 0.5)
                    }
                }
                .overlay(alignment: .bottom) {
                    if clean != nil { NameArt(match: match, size: CGSize(width: TallRow.size.width - 30, height: Pad.size(70)), words: 20, middle: true).padding(.bottom, novelty.labels[match.id] == nil ? 20 : 38) }
                }
                .overlay(alignment: .bottom) {
                    if let l = novelty.labels[match.id] {
                        Text(l).font(.system(size: 12, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 10).frame(height: 23)
                            .background(UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5, style: .continuous).fill(Color(red: 0.84, green: 0.13, blue: 0.18)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .spot(spot)
        }
        .buttonStyle(TileStyle())
        .contextMenu {
            Button(action: play) { Label("הפעלה", systemImage: "play.fill") }
            Button { Handoff.shared.toTV(match) } label: { Label("הפעלה בטלוויזיה", systemImage: "tv") }
            LessKey(match: match)
        } preview: { PosterPeek(match: match) }
        .accessibilityLabel(match.title)
        .task(id: match.id) {
            await art.ask(match)
            await novelty.look([match])
        }
    }
}

/// Single episodes of short comedies, other ones every day. Of a series that was begun it is the one that comes next.
@MainActor
final class ShortOnes: ObservableObject {
    static let shared = ShortOnes()
    struct One: Codable, Identifiable {
        var id: String { match.id }
        let match: MediaMatch
        let season: Int, number: Int
        let name: String?, minutes: Int?, still: URL?, line: String
        var episode: Episode { Episode(season: season, number: number, name: name, minutes: minutes, still: still) }
    }
    private struct Day: Codable { let day: Int; let list: [One] }
    @Published private(set) var list: [One] = []
    private var running = false
    private let file = URL.cachesDirectory.appendingPathComponent("short-ones.json")
    private static var today: Int { Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0 }
    private var day = 0

    init() {
        if let d = try? Data(contentsOf: file), let k = try? JSONDecoder().decode(Day.self, from: d) { list = k.list; day = k.day }
    }

    func load() async {
        guard !running, day != Self.today || list.isEmpty else { return }
        running = true
        defer { running = false }
        var pool: [Candidate] = []
        for p in 1...2 { pool += await Taste.discover("tv", "with_genres=35&without_genres=10762,10763,10767&with_runtime.gte=15&with_runtime.lte=32&vote_count.gte=700&vote_average.gte=7.5&with_original_language=en&sort_by=vote_count.desc", page: p) }
        pool = pool.filter { Taste.shared.vote(for: $0.match) != .disliked }
        guard pool.count >= 6 else { return }
        let today = Self.today
        // The same all day long, and another choice tomorrow.
        func mix(_ s: String) -> UInt64 { s.utf8.reduce(UInt64(today) &* 0x9E37_79B9_7F4A_7C15 ^ 0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } }
        let chosen = pool.sorted { mix($0.id) < mix($1.id) }.prefix(12)
        var out: [One] = []
        for c in chosen {
            guard let id = c.match.tmdb else { continue }
            var e = await GoOn.episode(c.match)
            if e == nil {
                guard let d = await TMDB.get("/tv/\(id)?language=he-IL") else { continue }
                let seasons = Episodes.seasons(in: d)
                guard !seasons.isEmpty else { continue }
                let n = mix(c.id + "s"), s = seasons[Int(n % UInt64(seasons.count))]
                let all = (await Episodes.load(show: id, season: s) ?? []).filter { $0.aired && $0.still != nil }
                guard !all.isEmpty else { continue }
                e = all[Int(mix(c.id + "e") % UInt64(all.count))]
            }
            guard let e, e.still != nil else { continue }
            var name = e.name
            if let n = name, !HebrewText.isHebrew(n), n.contains(where: \.isLetter), let he = await HebrewText.name(n) { name = he }
            out.append(One(match: c.match, season: e.season, number: e.number, name: name, minutes: e.minutes, still: e.still, line: Taste.genreLine(c)))
            if out.count == 10 { break }
        }
        guard out.count >= 4 else { return }
        withAnimation(.easeOut(duration: 0.3)) { list = out }
        day = today
        if let d = try? JSONEncoder().encode(Day(day: today, list: out)) { try? d.write(to: file, options: .atomic) }
    }
}

struct EpisodeShelf: View {
    let id: String
    let title: String
    let items: [MediaMatch]
    let open: (MediaMatch, String) -> Void
    @ObservedObject private var short = ShortOnes.shared

    private static let size = CGSize(width: Pad.size(250), height: Pad.size(141))

    var body: some View {
        let mine = Set(items.map(\.id)), list = short.list.filter { mine.contains($0.id) }
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold()).padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) { ForEach(list) { card($0) } }
                    .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .frame(height: Self.size.height + 92)
        }
    }

    private func card(_ o: ShortOnes.One) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { PlayerCenter.shared.play(o.match, episode: o.episode) } label: {
                Color(white: 0.13)
                    .frame(width: Self.size.width, height: Self.size.height)
                    .overlay { Poster(url: o.still, points: Self.size.width) }
                    .overlay(alignment: .bottom) { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).frame(height: 70) }
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 10) {
                            if let m = o.minutes, m > 0 { Text("\(m) דקות").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white) }
                            Image(systemName: "play.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.black).frame(width: 36, height: 36).background(Circle().fill(.white))
                        }
                        .padding(10)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .spot(id + o.id)
            }
            .buttonStyle(TileStyle())
            .accessibilityLabel("הפעלת \(o.match.title), \(o.episode.label)")
            .contextMenu { EpisodeMenu(match: o.match, episode: o.episode) }
            Button { open(o.match, id + o.id) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    NameArt(match: o.match, size: CGSize(width: 130, height: 32), words: 17).frame(height: 32, alignment: .leading)
                    Text("עונה \(o.season) פרק \(o.number)" + (o.name.map { ": \($0)" } ?? "")).font(.system(size: 14)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                    Text(o.line).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
                .frame(width: Self.size.width, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// The posters of the shelves. On the phone a little narrower, so that more of them stand in a row.
@MainActor
enum PosterSize {
    static let names = "posterNames"           // the name under each
    static let width = Pad.on ? Pad.size(116) : 106
    static let height = Pad.on ? Pad.size(174) : 159
}
