import Foundation

/// Where the opening of an episode begins and ends, as people have marked it. Two open lists know it; nothing but the number of the episode is sent.
enum Skips {
    enum Part: String {
        case intro = "דלג על ההקדמה", recap = "דלג על התקציר"
    }
    struct Span: Equatable { let part: Part; let from, to: Double }

    static func of(tmdb: Int?, imdb: String?, season: Int, episode: Int, length: Double) async -> [Span] {
        var out: [Span] = []
        if let tmdb { out = await read("https://api.theintrodb.org/v4/media?tmdb_id=\(tmdb)&season=\(season)&episode=\(episode)&duration_ms=\(Int(length * 1000))", length) }
        if !out.contains(where: { $0.part == .intro }), let imdb, imdb.hasPrefix("tt") {
            for s in await read("https://api.introdb.app/segments?imdb_id=\(imdb)&season=\(season)&episode=\(episode)", length) where !out.contains(where: { $0.part == s.part }) { out.append(s) }
        }
        return out
    }

    private static func read(_ address: String, _ length: Double) async -> [Span] {
        guard let u = URL(string: address), let (d, r) = try? await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: 12)), (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        return [("intro", Part.intro), ("recap", .recap)].flatMap { key, part -> [Span] in
            // The one answers with lists, the other with one of each; the times are called the same.
            (j[key] as? [[String: Any]] ?? (j[key] as? [String: Any]).map { [$0] } ?? []).compactMap { o in
                let from = ((o["start_ms"] as? NSNumber)?.doubleValue ?? 0) / 1000
                guard let to = (o["end_ms"] as? NSNumber).map({ $0.doubleValue / 1000 }) else { return nil }
                // An opening is short and not at the end. What doesn't look like one is not offered.
                return (4...300).contains(to - from) && to < length * 0.6 ? Span(part: part, from: from, to: to) : nil
            }
        }
    }
}
