import SwiftUI

/// A title that leads for weeks doesn't look the same for weeks: every few hours another of its good pictures stands there, upright or wide. Nothing is
/// exchanged before the eyes: what was learned now is used from the next time on.
@MainActor
final class Turn {
    static let shared = Turn()
    private struct Pics: Codable { var at: Date, posters: [String], clean: [String], wide: [String] }
    private var all: [String: Pics] = [:]
    private var slot = 0, since = Date(), unsaved = 0
    private var asking = Set<String>()
    private let file = URL.cachesDirectory.appendingPathComponent("turn.json")
    private static let hours = 8.0 * 3600

    private init() {
        if let d = try? Data(contentsOf: file), let a = try? JSONDecoder().decode([String: Pics].self, from: d) { all = a }
        again()
    }
    /// The app is opened, or comes back after a while.
    func again() {
        let n = Int(Date().timeIntervalSince1970 / Self.hours)
        if n != slot { slot = n; since = Date() }
    }

    private func pics(_ id: String) -> Pics? { all[id].flatMap { $0.at < since ? $0 : nil } }
    private func one(_ l: [String], _ id: String) -> String? {
        l.isEmpty ? nil : l[(slot + id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF }) % l.count]
    }
    func clean(_ id: String) -> String? { pics(id).flatMap { one($0.clean, id) } }
    func wide(_ id: String) -> String? { pics(id).flatMap { one($0.wide, id) } }
    /// The same title with the poster whose turn it is. Only posters in Hebrew, and only when there are several.
    static func of(_ m: MediaMatch) -> MediaMatch {
        guard let p = shared.pics(m.id), p.posters.count > 1, let s = shared.one(p.posters, m.id), let u = URL(string: "https://image.tmdb.org/t/p/w342\(s)") else { return m }
        return MediaMatch(title: m.title, year: m.year, type: m.type, tmdb: m.tmdb, imdb: m.imdb, poster: u, overview: m.overview, logo: m.logo)
    }

    /// Out of TMDB's "images" of a title, best voted first.
    func note(_ id: String, _ d: [String: Any]) {
        func take(_ k: String, _ language: String?, _ least: Int) -> [String] {
            Array((d[k] as? [[String: Any]] ?? []).filter { $0["iso_639_1"] as? String == language && ($0["width"] as? Int ?? 0) >= least }.compactMap { $0["file_path"] as? String }.prefix(5))
        }
        all[id] = Pics(at: Date(), posters: take("posters", "he", 600), clean: take("posters", nil, 1000), wide: take("backdrops", nil, 1280))
        unsaved += 1
        guard unsaved >= 8 else { return }
        unsaved = 0
        if all.count > 900 { for k in all.sorted(by: { $0.value.at < $1.value.at }).prefix(300).map(\.key) { all[k] = nil } }
        let all = all, file = file
        Task.detached(priority: .background) { if let d = try? JSONEncoder().encode(all) { try? d.write(to: file, options: .atomic) } }
    }
    /// For a poster that somebody stays at. Once in some days for each.
    func learn(_ m: MediaMatch) async {
        if let p = all[m.id], Date().timeIntervalSince(p.at) < 6 * 86400 { return }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard !Task.isCancelled, let id = m.tmdb, asking.insert(m.id).inserted else { return }
        defer { asking.remove(m.id) }
        guard let d = await TMDB.get("/\(m.type == "series" ? "tv" : "movie")/\(id)/images?include_image_language=he,en,null") else { return }
        note(m.id, d)
    }
}
