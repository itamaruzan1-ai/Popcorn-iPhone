import Foundation

/// What was watched in the player here, and where it stopped. The pages learn from it as the remote's do from the TV.
@MainActor
final class Watched: ObservableObject {
    static let shared = Watched()

    struct Spot: Codable {
        var at: Double
        var length: Double
        var date: Date
        var share: Double { length > 0 ? min(1, at / length) : 0 }
    }

    struct Entry: Codable {
        let match: MediaMatch
        var minutes: Double
        var last: Date
        var spots: [String: Spot]           // "m", or "2:5"

        static let enough = 0.9
        var seen: [String: Double] { spots.mapValues(\.share) }
        var finished: Int { spots.values.filter { $0.share >= Self.enough }.count }
        var weight: Double {
            let n = finished
            if match.type == "series" { return n >= 4 ? 1 : n >= 2 ? 0.85 : n == 1 ? 0.6 : 0 }
            return n > 0 ? 0.9 : 0
        }
    }

    private(set) var entries: [String: Entry] = [:]
    private(set) var changes = 0
    @Published private(set) var stamp = 0       // grows when something was written down, for the pages that show it
    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("watched.json")

    init() {
        if let d = try? Data(contentsOf: file), let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e }
    }

    static func part(_ e: Episode?) -> String { e?.id ?? "m" }

    /// Where to go on from. Not from the first moments, and not from the closing titles.
    func spot(_ m: MediaMatch, _ e: Episode?) -> Double {
        guard let s = entries[m.id]?.spots[Self.part(e)], s.at > 20, s.share < Entry.enough else { return 0 }
        return max(0, s.at - 4)
    }

    func put(_ m: MediaMatch, _ e: Episode?, at: Double, length: Double, minutes: Double) {
        guard length > 60, at >= 0 else { return }
        var n = entries[m.id] ?? Entry(match: m, minutes: 0, last: Date(), spots: [:])
        let before = n.weight
        n.spots[Self.part(e)] = Spot(at: at, length: length, date: Date())
        n.minutes += minutes
        n.last = Date()
        entries[m.id] = n
        if n.weight != before { changes += 1 }
    }

    /// What was watched here since then, for the TV.
    func since(_ d: Date) -> [(MediaMatch, String, Spot)] {
        entries.values.filter { $0.last > d }.flatMap { e in e.spots.filter { $0.value.date > d }.map { (e.match, $0.key, $0.value) } }.sorted { $0.2.date > $1.2.date }.prefix(300).map { $0 }
    }
    /// From the TV. The later one counts.
    func merge(_ m: MediaMatch, _ e: Episode?, _ s: Spot) {
        guard s.length > 60, s.date < Date().addingTimeInterval(86400) else { return }
        var n = entries[m.id] ?? Entry(match: m, minutes: 0, last: .distantPast, spots: [:])
        guard s.date > n.spots[Self.part(e)]?.date ?? .distantPast else { return }
        let before = n.weight, newest = s.date > n.last
        n.spots[Self.part(e)] = s
        n.last = max(n.last, s.date)
        entries[m.id] = n
        if n.weight != before { changes += 1 }
        guard newest else { return }
        RecentTitles.shared.add(m)
        if let e, let id = m.tmdb { Episodes.remember(show: id, season: e.season, number: e.number) }
    }

    /// From a backup. What is here and later stays.
    func restore(_ old: [String: Entry]) {
        for (id, e) in old {
            guard var n = entries[id] else { entries[id] = e; continue }
            for (k, s) in e.spots where s.date > n.spots[k]?.date ?? .distantPast { n.spots[k] = s }
            n.minutes = max(n.minutes, e.minutes)
            n.last = max(n.last, e.last)
            entries[id] = n
        }
        changes += 1
        save()
    }

    func save() {
        stamp += 1
        if entries.count > 400 {
            for (k, _) in entries.sorted(by: { $0.value.last < $1.value.last }).prefix(entries.count - 400) { entries[k] = nil }
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: file, options: .atomic) }
    }
}
