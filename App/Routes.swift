import SwiftUI

/// The addresses that widgets and notifications open: popcorntv://play/series/123?s=1&e=4, popcorntv://title/movie/123, popcorntv://search.
@MainActor
enum Routes {
    static func open(_ u: URL) {
        guard u.scheme == "popcorntv" else { return }
        let p = u.pathComponents.filter { $0 != "/" }
        switch u.host() {
        case "search":
            leave()
            Arrival.shared.place = .search
        case "title", "play":
            guard p.count == 2, ["movie", "series"].contains(p[0]), let id = Int(p[1]), id > 0 else { return }
            let play = u.host() == "play", q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func number(_ n: String) -> Int? { q.first { $0.name == n }?.value.flatMap { Int($0) } }
            Task {
                guard let m = await match(p[0], id) else { return }
                guard play else { leave(); return Arrival.shared.place = .title(m) }
                var e: Episode?
                if p[0] == "series" {
                    guard let s = number("s"), let n = number("e") else { return Arrival.shared.place = .title(m) }
                    // Meanwhile it may have gone on to another episode, here or on the TV.
                    e = Episode(season: s, number: n)
                    if let now = await GoOn.episode(m), now.season > s || (now.season == s && now.number > n) { e = now }
                }
                let center = PlayerCenter.shared
                guard center.request != nil else { return center.play(m, episode: e) }
                if center.model?.match.id == m.id { return }        // it plays already
                center.go(PlayRequest(match: m, episode: e))
            }
        default:
            // A tap on the small remote opens the large one, and that one brings its own to the island.
            guard let remote = URL(string: "gabrielshalat://remote") else { return }
            UIApplication.shared.open(remote) { opened in if opened { TVIsland.shared.end() } }
        }
    }

    /// What lies over the pages goes away.
    private static func leave() {
        PlayerCenter.shared.settings = false
        PlayerCenter.shared.model?.closing = true
    }

    private static func match(_ type: String, _ id: Int) async -> MediaMatch? {
        let key = "\(type):\(id)"
        if let m = Watched.shared.entries[key]?.match ?? Taste.shared.entries.first(where: { $0.id == key })?.match { return m }
        let b = Board.load()
        if let t = (b.tonight + b.going.map(\.title) + b.soon.map(\.title)).first(where: { $0.id == key }) {
            return MediaMatch(title: t.title, year: t.year, type: t.type, tmdb: id, imdb: nil, poster: t.poster, overview: nil)
        }
        let kind = type == "series" ? "tv" : "movie"
        return await TMDB.get("/\(kind)/\(id)?language=he-IL").flatMap { Candidate($0, kind: kind)?.match }
    }
}
