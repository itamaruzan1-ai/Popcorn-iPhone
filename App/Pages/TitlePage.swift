import SwiftUI

/// A movie or series before playing it: picture, details and synopsis.
struct TitlePage: View {
    let match: MediaMatch
    let busy: Bool
    var posterSpot: String? = nil           // where a flying poster lands
    var posterVisible = true
    var pulling: (CGFloat) -> Void = { _ in }
    var pulledDown: () -> Void = {}          // back to where it was opened from
    var another: ((MediaMatch, String) -> Void)?        // one of "more like this", and the place its poster is in
    var person: ((PersonPage.Visit) -> Void)?           // one of the actors
    let play: (Episode?) -> Void

    private struct Star: Identifiable { let id: Int; let name: String; let face: URL; var part: String? }       // and whom they play
    @AppStorage(SeriesLook.key) private var seriesLook = SeriesLook.classic
    @State private var cast: [Star] = []
    @State private var alike: [MediaMatch] = []
    @State private var known = false            // the details came
    @State private var seasons: [Int] = []
    @State private var atTop = true
    @State private var choosing = false         // the list of episodes is open
    @State private var overview: String?
    @State private var backdrop: URL?
    @State private var noBackdrop = false       // nowhere to be found: the poster itself is the picture
    @State private var facts: [String] = []
    @State private var rating: Double = 0
    @State private var genres = ""
    @State private var loaded = false
    @State private var logo: TitleLogo.Art?
    @State private var trailer: Trailer?
    @State private var showTrailer = false
    @ObservedObject private var taste = Taste.shared
    @ObservedObject private var favorites = Favorites.shared

    var body: some View {
        Group {
            if match.type == "series" && match.tmdb != nil && seriesLook == .open {
                SeriesPage(match: match, busy: busy, posterSpot: posterSpot, posterVisible: posterVisible, backdrop: backdrop, overview: overview, loaded: known || (loaded && overview != nil),
                           facts: facts, rating: rating, genres: genres, seasons: seasons, names: cast.map { HebrewText.isHebrew($0.name) ? $0.name : Person.name($0.id) ?? $0.name },
                           alike: alike, another: another, play: play, atTop: $atTop) { faces }
            } else { classic }
        }
        .contentShape(Rectangle())
        .gesture(PullDown(atTop: atTop, changed: pulling, ended: { go in
            pulling(0)
            if go { pulledDown() }
        }))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(isPresented: $showTrailer) {
            if let trailer { TrailerSheet(trailer: trailer, title: match.title) }
        }
    }

    private var classic: some View {
        VStack(spacing: 0) {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                hero
                VStack(alignment: .leading, spacing: 14) {
                NewsLine(match: match).padding(.bottom, -10)
                Text(match.title)
                    .font(.title.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, -8)           // the facts belong to it
                HStack(spacing: 8) {
                    if rating > 0 {
                        Label(String(format: "%.1f", rating), systemImage: "star.fill").foregroundStyle(.yellow)
                    }
                    Text(([match.year, facts.isEmpty ? (match.type == "series" ? "סדרה" : "סרט") : nil].compactMap { $0 } + facts).joined(separator: " · "))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .font(.subheadline)
                if !genres.isEmpty { Text(genres).font(.subheadline).foregroundStyle(.white.opacity(0.75)) }
                OfferLine(match: match)
                actions
                if let overview {
                    MoreText(text: overview)
                } else if loaded {
                    Text("אין תקציר זמין.").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0..<3, id: \.self) { i in Shimmer().frame(height: 14).padding(.trailing, i == 2 ? 120 : 0) }
                    }
                }
                if choosing, seasons.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 24).id("episodes")
                } else if choosing, let id = match.tmdb {
                    EpisodesView(show: id, seasons: seasons, busy: busy, scrollTo: { target in
                        withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(target, anchor: .center) }
                    }) { e in
                        Haptics.click()
                        play(e)
                    }
                    .environment(\.openTitle, match)
                    .id("episodes")
                    .transition(.opacity)
                }
                }
                .frame(maxWidth: Pad.on ? 860 : .infinity, alignment: .leading)     // long lines are hard to read
                .padding(.horizontal, 20)
                if !choosing {
                    if cast.count > 2 { faces.padding(.top, 14).transition(.opacity) }
                    if alike.count > 2, another != nil { more.padding(.top, 14).transition(.opacity) }
                }
            }
            .padding(.bottom, 36)
            .containerRelativeFrame(.horizontal, alignment: .leading)       // as wide as the screen, whatever is in it
        }
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: choosing) { _, on in
            guard on else { return }
            Task {
                try? await Task.sleep(nanoseconds: 80_000_000)
                withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo("episodes", anchor: UnitPoint(x: 0.5, y: 0.12)) }
            }
        }
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 2 } action: { _, top in atTop = top }
        }
        .sharpScrollEdges()
        .mask {         // the text ends softly above the buttons, never behind them
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 30)
            }
            .ignoresSafeArea(edges: .top)
        }
            HStack(spacing: 10) {
                PlayKey(match: match, play: { play(nil) }) {
                    HStack(spacing: 10) {
                        if busy { ProgressView().tint(.black) } else { Image(systemName: "play.fill") }
                        GoOnLabel(match: match, busy: busy)
                    }
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(Capsule().fill(.white))
                    .overlay(alignment: .bottom) { WatchBar(match: match) }
                }
                .disabled(busy)
                MoreKey(match: match, size: 54)
                if match.type != "series" { DownloadKey(match: match, size: 54, glass: true) }
                if hasEpisodes {
                    Button {
                        Haptics.tick()
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { choosing.toggle() }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: choosing ? "xmark" : "list.and.film").contentTransition(.symbolEffect(.replace))
                            Text("פרקים")
                        }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 112, height: 54)
                        .glassKey(Capsule())
                    }
                    .buttonStyle(TileStyle())
                    .accessibilityLabel(choosing ? "סגירת רשימת הפרקים" : "בחירת פרק ידנית")
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .frame(maxWidth: Pad.on ? 620 : .infinity)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
    }

    /// The picture runs to the edges, under the back button, and melts into the page.
    private var hero: some View {
        // One picture all along: the poster's colors, blurred, until the wide picture takes its place.
        // It lies over an empty place of the right size: a picture that fills a height is wider than the screen, and as the content itself
        // it would stretch the whole page with it.
        Color.clear
            .frame(height: Pad.on ? 500 : 306)
            .overlay {
                Poster(url: backdrop ?? match.poster, bare: true)
                    .blur(radius: backdrop == nil && !noBackdrop ? 26 : 0, opaque: true)
                    .overlay(Color.black.opacity(backdrop != nil ? 0 : noBackdrop ? 0.15 : 0.35))
            }
            .clipped()
            .mask {
                // It melts slowly, with no line where it ends.
                LinearGradient(stops: [.init(color: .black, location: 0.42), .init(color: .black.opacity(0.86), location: 0.56), .init(color: .black.opacity(0.55), location: 0.7),
                                       .init(color: .black.opacity(0.24), location: 0.83), .init(color: .black.opacity(0.07), location: 0.93), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 16) {
                    Poster(url: match.poster, points: Pad.on ? 170 : 98)
                        .frame(width: Pad.on ? 170 : 98, height: Pad.on ? 255 : 147)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(radius: 10)
                        .opacity(posterVisible ? 1 : 0)
                        .spot(posterSpot ?? "title.other")
                    TitleLogo(art: logo)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.bottom, 8)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
            }
    }

    /// Trailer, "want to watch" and the votes that teach the suggestions.
    private var actions: some View {
        HStack(spacing: 8) {
            if let trailer {
                Button {
                    Haptics.click()
                    showTrailer = true
                } label: {
                    Label(trailer.hebrew ? "טריילר בעברית" : "טריילר", systemImage: "play.rectangle.fill")
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .clearGlass(Capsule())
                }
                .buttonStyle(TileStyle())
                .transition(.opacity)
            }
            vote("bookmark.fill", .want, .green, "רוצה לראות")
            vote("hand.thumbsup.fill", .liked, .green, "אהבתי")
            vote("hand.thumbsdown.fill", .disliked, .red, "לא אהבתי")
            if trailer == nil { Spacer(minLength: 0) }
        }
    }

    private func vote(_ symbol: String, _ v: Taste.Vote, _ color: Color, _ name: String) -> some View {
        let on = taste.vote(for: match) == v
        return Button {
            if on { Haptics.tick() } else if v == .liked { Haptics.liked() } else if v == .want { Haptics.saved() } else { Haptics.click() }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { taste.set(on ? nil : v, for: match) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(on ? .black : .white)
                .frame(width: 44, height: 44)
                .clearGlass(Circle(), lit: on ? color : nil)
        }
        .buttonStyle(TileStyle())
        .accessibilityLabel(name)
    }

    /// A series has the key from the first moment, also while the net is slow.
    private var hasEpisodes: Bool { match.type == "series" && match.tmdb != nil && !(known && seasons.isEmpty) }

    private var faces: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("שחקנים").font(.title3.bold()).padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(cast) { a in
                        let place = "face.\(match.id).\(a.id)"
                        let name = HebrewText.isHebrew(a.name) ? a.name : Person.name(a.id) ?? a.name
                        Button { person?(.init(id: a.id, name: name, face: a.face, source: place)) } label: {
                            VStack(spacing: 7) {
                                Poster(url: a.face).frame(width: Pad.size(72), height: Pad.size(72)).clipShape(Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.7))
                                    .spot(place)
                                VStack(spacing: 2) {
                                    Text(name).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.9)).lineLimit(2)
                                    if let part = a.part { Text(part).font(.caption2).foregroundStyle(.white.opacity(0.5)).lineLimit(2).transition(.opacity) }
                                }
                                .multilineTextAlignment(.center)
                            }
                            .frame(width: Pad.size(80))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(TileStyle())
                        .allowsHitTesting(person != nil)
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .frame(height: Pad.size(72) + 70)
        }
    }

    private var more: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("עוד בסגנון הזה").font(.title3.bold()).padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(alike) { m in
                        let place = "more.\(match.id).\(m.id)"
                        Button { another?(m, place) } label: {
                            Color(white: 0.13).frame(width: Pad.size(116), height: Pad.size(174))
                                .overlay { Poster(url: m.poster, points: Pad.size(115)) }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .spot(place)
                        }
                        .buttonStyle(TileStyle())
                        .accessibilityLabel(m.title)
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .frame(height: Pad.size(174))
        }
    }

    /// "Scott Lang / Ant-Man (voice)" → "Scott Lang"
    private static func part(_ s: String?) -> String? {
        guard let s, let first = s.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression).components(separatedBy: "/").first?.trimmingCharacters(in: .whitespaces),
              !first.isEmpty, first.range(of: "^(self|himself|herself|עצמו|עצמה)\\b", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return first
    }
    /// The parts are written in English there. A few at a time, and what can't be put in Hebrew stays as it is.
    private func partsInHebrew() async {
        let left = cast.filter { $0.part.map { !HebrewText.isHebrew($0) } ?? false }
        for start in stride(from: 0, to: left.count, by: 4) {
            let new = await withTaskGroup(of: (Int, String?).self) { g in
                for a in left[start..<min(start + 4, left.count)] { g.addTask { (a.id, await HebrewText.name(a.part ?? "")) } }
                var out: [Int: String] = [:]
                for await (id, s) in g { if let s, s.range(of: "[A-Za-z]", options: .regularExpression) == nil { out[id] = s } }
                return out
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { for i in cast.indices { if let s = new[cast[i].id] { cast[i].part = s } } }
        }
    }

    /// 159 → "2 שעות ו־39 דקות"
    private static func long(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        let hours = h == 0 ? nil : h == 1 ? "שעה" : h == 2 && m == 0 ? "שעתיים" : "\(h) שעות"
        guard m > 0 else { return hours ?? "" }
        guard let hours else { return m == 1 ? "דקה" : "\(m) דקות" }
        return hours + (m == 1 ? " ודקה" : " ו־\(m) דקות")
    }

    /// A wide picture: the title's own, any other of it, one from its last episodes, or the trailer's.
    private func wide(_ path: String, kind: String, id: Int) async -> URL? {
        func ready(_ address: String) async -> URL? {
            guard let u = URL(string: address), let i = await Pictures.shared.load(u), i.size.width * i.scale > 400 else { return nil }
            return u
        }
        func tmdb(_ file: Any?) async -> URL? {
            guard let f = file as? String else { return nil }
            return await ready("https://image.tmdb.org/t/p/w780\(f)")
        }
        var d = await TMDB.get(path + "?language=he-IL")
        if d == nil { d = await TMDB.get(path + "?language=he-IL") }        // the network hiccuped
        if let u = await tmdb(d?["backdrop_path"]) { return u }
        let more = (await TMDB.get(path + "/images"))?["backdrops"] as? [[String: Any]] ?? []
        for b in more.prefix(2) { if let u = await tmdb(b["file_path"]) { return u } }
        if kind == "tv", let d {
            for s in Episodes.seasons(in: d).suffix(2).reversed() {
                let list = (await TMDB.get("/tv/\(id)/season/\(s)"))?["episodes"] as? [[String: Any]] ?? []
                if let still = list.compactMap({ $0["still_path"] as? String }).first, let u = await tmdb(still) { return u }
            }
        }
        if let t = await Trailer.find(kind: kind, id: id) { return await ready("https://i.ytimg.com/vi/\(t.id)/maxresdefault.jpg") }
        return nil
    }

    private func load() async {
        overview = match.overview.flatMap { $0.isEmpty ? nil : $0 }
        defer { loaded = true }
        guard let id = match.tmdb else { return }
        let kind = match.type == "series" ? "tv" : "movie"
        let path = "/\(kind)/\(id)"
        Task {
            let t = await Trailer.find(kind: kind, id: id)
            withAnimation { trailer = t }
        }
        Task {
            // Asked on its own, so that nothing else can hold the picture back. Mostly it is known from the list the title was on.
            var u: URL?
            // The one that is known already stands there at once, small if need be. A scene of the film takes its place when it was chosen, once for each title.
            @MainActor func show(_ new: URL) { withAnimation(.easeOut(duration: backdrop == nil ? 0.25 : 0.7)) { backdrop = new; noBackdrop = false } }
            @MainActor func scene() -> URL? { Scenes.known(match.id).flatMap { $0.isEmpty ? nil : URL(string: "https://image.tmdb.org/t/p/w780\($0)") } }
            if let known = scene() ?? Backdrops.shared.url(match.id) {
                if Pictures.shared.ready(known) == nil, let small = Poster.sized(known, 300) {
                    let quick = Task { if await Pictures.shared.load(small) != nil, backdrop == nil, !Task.isCancelled { show(small) } }
                    if await Pictures.shared.load(known) != nil { u = known }
                    quick.cancel()
                } else { u = known }
            }
            if u == nil { u = await wide(path, kind: kind, id: id) }
            if let u { show(u) } else { withAnimation(.easeOut(duration: 0.25)) { noBackdrop = backdrop == nil } }
            if Scenes.known(match.id) == nil {
                await Scenes.choose(match, path)
                if let s = scene(), s != u, await Pictures.shared.load(s) != nil { u = s; show(s) }
            }
            // A light one first, and in a moment the sharp one in its place.
            if let u, let sharp = Poster.sized(u, 1280), sharp != u, await Pictures.shared.load(sharp) != nil { backdrop = sharp }
        }
        // A page without its details has no length, no episodes and no trailer. As long as it is open they are asked for again.
        var details: [String: Any]?, pause = 1.5
        for _ in 0..<9 {
            details = await TMDB.get(path + "?language=he-IL&append_to_response=images,credits,recommendations&include_image_language=he,en,null")
            guard details == nil, !Task.isCancelled else { break }
            loaded = true
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            pause = min(12, pause * 1.7)
        }
        logo = TitleLogo.pick(details?["images"])
        TitleLogo.remember(logo, for: match)
        guard let d = details else { return }
        withAnimation(.easeOut(duration: 0.3)) {
            if let o = d["overview"] as? String, !o.isEmpty { overview = o }
            rating = d["vote_average"] as? Double ?? 0
            genres = (d["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: " · ")
            if let m = d["runtime"] as? Int, m > 0 { facts = [Self.long(m)] }
            if kind == "tv" { seasons = Episodes.seasons(in: d) }
            if let n = d["number_of_seasons"] as? Int, n > 0 { facts = [n == 1 ? "עונה אחת" : "\(n) עונות"] }
            known = true
        }
        if pause > 1.5, trailer == nil {            // the net was gone, so the trailer wasn't found either
            Task {
                let t = await Trailer.find(kind: kind, id: id)
                withAnimation { if trailer == nil { trailer = t } }
            }
        }
        let people = ((d["credits"] as? [String: Any])?["cast"] as? [[String: Any]] ?? []).compactMap { a -> Star? in
            guard let id = a["id"] as? Int, let name = a["name"] as? String, let face = a["profile_path"] as? String,
                  let u = URL(string: "https://image.tmdb.org/t/p/w185\(face)") else { return nil }
            return Star(id: id, name: name, face: u, part: Self.part(a["character"] as? String))
        }
        func titles(_ v: Any?) -> [MediaMatch] { ((v as? [String: Any])?["results"] as? [[String: Any]] ?? []).compactMap { Candidate($0, kind: kind) }.filter(\.close).map(\.match) }
        var near = titles(d["recommendations"])
        if near.count < 6 { near += titles(await TMDB.get(path + "/similar?language=he-IL")) }
        var met = Set([match.id])
        near = near.filter { met.insert($0.id).inserted }
        met = []
        withAnimation(.easeOut(duration: 0.3)) {
            var ids = Set<Int>()
            cast = Array(people.filter { ids.insert($0.id).inserted }.prefix(14))
            alike = Array(near.prefix(14))
        }
        Task { await partsInHebrew() }
        if overview == nil, let en = await TMDB.get(path + "?language=en-US"),
           let o = en["overview"] as? String, !o.isEmpty {
            overview = o
            if let he = await HebrewText.translate(o) { withAnimation(.easeInOut(duration: 0.3)) { overview = he } }
        }
    }
}

