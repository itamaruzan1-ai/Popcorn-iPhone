import Foundation
import UIKit

struct MediaMatch: Identifiable, Hashable, Codable {
    var id: String { "\(type):\(tmdb.map(String.init) ?? imdb ?? title)" }
    let title: String
    let year: String?
    let type: String          // movie / series
    let tmdb: Int?
    let imdb: String?
    let poster: URL?
    let overview: String?
    var logo: URL? = nil

    /// Nuvio deep link that opens this title's page.
    var nuvioLink: String {
        if let tmdb { return "nuvio://tmdb/\(type)/\(tmdb)" }
        return "nuvio://\(type)/\(imdb ?? "")"
    }
}

/// Finds a movie or a series by its name, in Hebrew or in English.
@MainActor
enum MediaLauncher {
    private static var store: Store { Store.shared }

    /// Siri writes numbers as words ("אסקימו לימון חמש") – turn them into digits.
    static func normalizeSpoken(_ text: String) -> String {
        let numbers: [String: String] = [
            "אחת": "1", "אחד": "1", "שתיים": "2", "שתים": "2", "שניים": "2", "שנים": "2",
            "שלוש": "3", "שלושה": "3", "ארבע": "4", "ארבעה": "4", "חמש": "5", "חמישה": "5",
            "שש": "6", "שישה": "6", "שבע": "7", "שבעה": "7", "שמונה": "8", "תשע": "9", "תשעה": "9",
            "עשר": "10", "עשרה": "10", "אחת עשרה": "11",
            "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6",
            "seven": "7", "eight": "8", "nine": "9", "ten": "10",
        ]
        let words = text.split(separator: " ").map(String.init)
        var out: [String] = []
        for w in words {
            if w == "חלק" || w.lowercased() == "part" { continue }       // "חלק חמש" → "5"
            out.append(numbers[w.lowercased()] ?? w)
        }
        return out.joined(separator: " ")
    }

    /// Results that contain all the numbers of the query (and more of its words) come first.
    private static func rank(_ results: [MediaMatch], for query: String) -> [MediaMatch] {
        let words = query.split(separator: " ").map(String.init)
        let digits = words.filter { $0.allSatisfy(\.isNumber) }
        func score(_ m: MediaMatch) -> Int {
            var sc = 0
            let title = m.title
            for d in digits where title.range(of: "(^|\\D)\(d)(\\D|$)", options: .regularExpression) != nil { sc += 10 }
            if !digits.isEmpty && digits.allSatisfy({ d in title.contains(d) }) == false { sc -= 5 }
            for w in words where w.count > 1 && title.contains(w) { sc += 2 }
            return sc
        }
        return results.enumerated()
            .sorted { a, b in
                let sa = score(a.element), sb = score(b.element)
                return sa != sb ? sa > sb : a.offset < b.offset
            }
            .map(\.element)
    }

    private static var liveCache: [String: [MediaMatch]] = [:]

    /// Search while typing: one quick request, remembered so deleting a letter is instant.
    /// nil = the request failed or a newer one replaced it.
    static func liveSearch(_ query: String) async -> [MediaMatch]? {
        let q = normalizeSpoken(query.trimmingCharacters(in: .whitespacesAndNewlines))
        if let hit = liveCache[q] { return hit }
        guard let r = await searchTMDB(q), !Task.isCancelled else { return nil }
        let ranked = rank(r, for: q)
        if liveCache.count > 200 { liveCache.removeAll() }
        liveCache[q] = ranked
        return ranked
    }

    /// nil = request failed, [] = no results.
    private static func searchTMDB(_ q: String) async -> [MediaMatch]? {
        let key = store.tmdbKey.trimmingCharacters(in: .whitespaces)
        var comps = URLComponents(string: "https://api.themoviedb.org/3/search/multi")!
        var items = [URLQueryItem(name: "query", value: q), URLQueryItem(name: "language", value: "he-IL")]
        let bearer = key.count > 40
        if !bearer { items.append(URLQueryItem(name: "api_key", value: key)) }
        comps.queryItems = items
        var r = URLRequest(url: comps.url!, timeoutInterval: 10)
        if bearer { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = j["results"] as? [[String: Any]] else { return nil }
        return results.compactMap { o in
            let mt = o["media_type"] as? String
            guard mt == "movie" || mt == "tv", let id = o["id"] as? Int else { return nil }
            let isTV = mt == "tv"
            let date = (o[isTV ? "first_air_date" : "release_date"] as? String) ?? ""
            let poster = (o["poster_path"] as? String).flatMap { URL(string: "https://image.tmdb.org/t/p/w185\($0)") }
            return MediaMatch(title: (o[isTV ? "name" : "title"] as? String) ?? "",
                              year: date.count >= 4 ? String(date.prefix(4)) : nil,
                              type: isTV ? "series" : "movie", tmdb: id, imdb: nil, poster: poster,
                              overview: o["overview"] as? String)
        }
    }
}

@MainActor
final class RecentTitles: ObservableObject {
    static let shared = RecentTitles()
    @Published private(set) var items: [MediaMatch] = []
    private let key = "recentTitles"

    init() {
        if let d = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([MediaMatch].self, from: d) {
            items = list
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) }
    }

    func add(_ m: MediaMatch) {
        let existingLogo = items.first(where: { $0.id == m.id })?.logo
        items.removeAll { $0.id == m.id }
        var item = m
        if item.logo == nil { item.logo = existingLogo }
        items.insert(item, at: 0)
        if items.count > 20 { items = Array(items.prefix(20)) }
        save()
        if item.logo == nil {
            Task {
                guard let logo = await Self.findLogo(item),
                      let i = self.items.firstIndex(where: { $0.id == item.id }) else { return }
                self.items[i].logo = logo
                self.save()
            }
        }
    }

    /// From a backup: after what is here already.
    func bring(_ list: [MediaMatch], gone old: [String: Date]) {
        items = Array((items + list.filter { m in !items.contains { $0.id == m.id } }).prefix(20))
        gone.merge(old) { max($0, $1) }
        UserDefaults.standard.set(gone, forKey: "goneFromShelves")
        save()
    }

    func remove(at offsets: IndexSet) {
        items.remove(atOffsets: offsets)
        save()
    }

    func clear() {
        items = []
        save()
    }

    func remove(_ m: MediaMatch) {
        items.removeAll { $0.id == m.id }
        save()
    }

    // MARK: taken off a shelf

    /// "continue|movie:12" or "watched|*series", and when. What is watched after that comes back by itself; the place in the film is kept.
    private(set) var gone = UserDefaults.standard.dictionary(forKey: "goneFromShelves") as? [String: Date] ?? [:]

    func isOff(_ shelf: String, _ m: MediaMatch, since: Date) -> Bool {
        max(gone["\(shelf)|\(m.id)"] ?? .distantPast, gone["\(shelf)|*\(m.type)"] ?? .distantPast) >= since
    }
    /// One title, or the whole shelf of films or of series.
    func takeOff(_ shelf: String, _ m: MediaMatch?, kind: WatchKind) {
        Taste.shared.objectWillChange.send()
        if let m { gone["\(shelf)|\(m.id)"] = Date() } else { gone["\(shelf)|*\(kind.rawValue)"] = Date() }
        UserDefaults.standard.set(gone, forKey: "goneFromShelves")
        guard shelf == "continue" else { return }
        items.removeAll { m == nil ? $0.type == kind.rawValue : $0.id == m?.id }
        save()
    }

    /// Title logo: TMDB (Hebrew, then English), or Stremio's logo service by IMDb id.
    static func findLogo(_ m: MediaMatch) async -> URL? {
        if let id = m.tmdb {
            let kind = m.type == "series" ? "tv" : "movie"
            if let j = await TMDB.get("/\(kind)/\(id)/images?include_image_language=he,en,null"),
               let logos = j["logos"] as? [[String: Any]], !logos.isEmpty {
                func pick(_ lang: String?) -> [String: Any]? {
                    logos.first { ($0["iso_639_1"] as? String) == lang }
                }
                if let l = pick("he") ?? pick("en") ?? logos.first,
                   let path = l["file_path"] as? String {
                    return URL(string: "https://image.tmdb.org/t/p/w300\(path)")
                }
            }
        }
        if let imdb = m.imdb {
            return URL(string: "https://images.metahub.space/logo/medium/\(imdb)/img")
        }
        return nil
    }
}

/// Small TMDB helper (API key or read-access token).
enum TMDB {
    static func get(_ pathAndQuery: String) async -> [String: Any]? {
        let key = Store.shared.tmdbKey.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        let bearer = key.count > 40
        var s = "https://api.themoviedb.org/3" + pathAndQuery
        if !bearer { s += (pathAndQuery.contains("?") ? "&" : "?") + "api_key=" + key }
        guard let url = URL(string: s) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 12)
        if bearer { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        // A page with many shelves asks for a lot at once. Whoever is told to wait, or lost the net for a moment, asks again.
        for pause in [0.7, 1.8, 0] {
            let answer = try? await URLSession.shared.data(for: r), code = (answer?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200, let d = answer?.0 { return try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
            guard pause > 0, code == 0 || code == 429 || code >= 500, !Task.isCancelled else { return nil }
            try? await Task.sleep(nanoseconds: UInt64((pause + Double.random(in: 0...0.5)) * 1_000_000_000))
        }
        return nil
    }
}
