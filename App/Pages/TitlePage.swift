import SwiftUI

/// A movie or series before playing it: picture, details and synopsis.
struct TitlePage: View {
    let match: MediaMatch
    let busy: Bool
    var posterSpot: String? = nil           // where a flying poster lands
    var posterVisible = true
    var pulling: (CGFloat) -> Void = { _ in }
    var pulledDown: () -> Void = {}          // back to where it was opened from
    let play: (Episode?) -> Void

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
                    Text(([match.year, match.type == "series" ? "סדרה" : "סרט"].compactMap { $0 } + facts).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                if !genres.isEmpty { Text(genres).font(.subheadline).foregroundStyle(.secondary) }
                actions
                if let overview {
                    Text(overview).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                } else if loaded {
                    Text("אין תקציר זמין.").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0..<3, id: \.self) { i in Shimmer().frame(height: 14).padding(.trailing, i == 2 ? 120 : 0) }
                    }
                }
                if choosing, let id = match.tmdb {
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
            }
            .padding(.bottom, 36)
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
                }
                .disabled(busy)
                MoreKey(match: match, size: 54)
                if !seasons.isEmpty {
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

    /// The picture runs to the edges, under the back button, and melts into the page.
    private var hero: some View {
        // One picture all along: the poster's colors, blurred, until the wide picture takes its place.
        Poster(url: backdrop ?? match.poster)
            .blur(radius: backdrop == nil && !noBackdrop ? 26 : 0, opaque: true)
            .overlay(Color.black.opacity(backdrop != nil ? 0 : noBackdrop ? 0.15 : 0.35))
            .frame(maxWidth: .infinity)
            .frame(height: Pad.on ? 440 : 254)
            .clipped()
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 16) {
                    Poster(url: match.poster, points: Pad.on ? 150 : 80)
                        .frame(width: Pad.on ? 150 : 80, height: Pad.on ? 225 : 120)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                        .frame(height: 46)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(TileStyle())
                .transition(.opacity)
            }
            Button {
                Haptics.tick()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { favorites.toggle(match) }
            } label: {
                Image(systemName: "star.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(favorites.contains(match) ? .black : .white)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(favorites.contains(match) ? Color.yellow : Color.white.opacity(0.12)))
            }
            .buttonStyle(TileStyle())
            .accessibilityLabel("מועדפים")
            vote("bookmark.fill", .want, .green, "רוצה לראות")
            vote("hand.thumbsup.fill", .liked, .green, "אהבתי")
            vote("hand.thumbsdown.fill", .disliked, .red, "לא אהבתי")
            if trailer == nil { Spacer(minLength: 0) }
        }
    }

    private func vote(_ symbol: String, _ v: Taste.Vote, _ color: Color, _ name: String) -> some View {
        let on = taste.vote(for: match) == v
        return Button {
            Haptics.tick()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { taste.set(on ? nil : v, for: match) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(on ? .black : .white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(on ? color : Color.white.opacity(0.12)))
        }
        .buttonStyle(TileStyle())
        .accessibilityLabel(name)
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
            if let known = Backdrops.shared.url(match.id) {
                if Pictures.shared.ready(known) != nil { u = known } else if await Pictures.shared.load(known) != nil { u = known }
            }
            if u == nil { u = await wide(path, kind: kind, id: id) }
            withAnimation(.easeOut(duration: 0.25)) {
                backdrop = u
                noBackdrop = u == nil
            }
            // A light one first, and in a moment the sharp one in its place.
            if let u, let sharp = Poster.sized(u, 1280), sharp != u, await Pictures.shared.load(sharp) != nil { backdrop = sharp }
        }
        let details = await TMDB.get(path + "?language=he-IL&append_to_response=images&include_image_language=he,en,null")
        logo = TitleLogo.pick(details?["images"])
        TitleLogo.remember(logo, for: match)
        guard let d = details else { return }
        withAnimation(.easeOut(duration: 0.3)) {
            if let o = d["overview"] as? String, !o.isEmpty { overview = o }
            rating = d["vote_average"] as? Double ?? 0
            genres = (d["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: " · ")
            if let m = d["runtime"] as? Int, m > 0 { facts = ["\(m) דק׳"] }
            if kind == "tv" { seasons = Episodes.seasons(in: d) }
            if let n = d["number_of_seasons"] as? Int, n > 0 { facts = [n == 1 ? "עונה אחת" : "\(n) עונות"] }
        }
        if overview == nil, let en = await TMDB.get(path + "?language=en-US"),
           let o = en["overview"] as? String, !o.isEmpty {
            overview = o
            if let he = await HebrewText.translate(o) { withAnimation(.easeInOut(duration: 0.3)) { overview = he } }
        }
    }
}

