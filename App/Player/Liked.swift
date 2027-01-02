import Foundation

/// Whoever leaves the source that began by itself for another one, and stays with it, tells what is good here. For the same title that very release
/// comes first from then on, and for others what it is like counts a little: who made it, its picture, and the add-on it came from.
@MainActor
enum Liked {
    struct Mark: Codable {
        let file: String, group: String?, addon: String, lines: Int, dub: Bool        // the add-on by its name: its address may hold a personal key
        var at = Date()
    }
    private static let d = UserDefaults.standard
    private static var titles: [String: Mark] = d.data(forKey: "liked.titles").flatMap { try? JSONDecoder().decode([String: Mark].self, from: $0) } ?? [:]
    private static var traits: [String: Double] = d.dictionary(forKey: "liked.traits") as? [String: Double] ?? [:]

    static var any: Bool { !titles.isEmpty || !traits.isEmpty }
    static func mark(_ m: MediaMatch) -> Mark? { titles[m.id] }

    static func learn(_ m: MediaMatch, _ s: Source) {
        guard !s.isLocal else { return }
        // The same one again says nothing new about what is liked in general.
        if titles[m.id]?.file != s.file {
            for k in traits.keys { traits[k]! *= 0.97 }              // what was long ago counts less
            for k in kinds(s) { traits[k, default: 0] += 1 }
            traits = traits.filter { $0.value > 0.3 }
        }
        titles[m.id] = Mark(file: s.file, group: s.group, addon: s.addon, lines: s.facts.lines, dub: s.facts.dub)
        if titles.count > 250 { for k in titles.sorted(by: { $0.value.at < $1.value.at }).prefix(50).map(\.key) { titles[k] = nil } }
        d.set(try? JSONEncoder().encode(titles), forKey: "liked.titles")
        d.set(traits, forKey: "liked.traits")
    }
    static func forget() { titles = [:]; traits = [:]; d.removeObject(forKey: "liked.titles"); d.removeObject(forKey: "liked.traits") }

    /// Like so many megabits a second more. Never enough to take something heavier than the network carries, or a lower picture.
    static func bonus(_ s: Source) -> Double { min(8, kinds(s).reduce(0) { $0 + min(4, (traits[$1] ?? 0) * 1.5) }) }

    private static func kinds(_ s: Source) -> [String] {
        [team(s.file).map { "team:" + $0 }, s.facts.hdr.map { "hdr:" + $0 }, s.facts.codec.map { "codec:" + $0 }, "from:" + s.addon].compactMap { $0 }
    }
    /// "Film.2023.2160p.WEB-DL-CMRG.mkv": whoever made it signs at the end.
    private static func team(_ file: String) -> String? {
        let name = file.replacingOccurrences(of: #"\.[A-Za-z0-9]{2,4}$"#, with: "", options: .regularExpression)
        guard let r = name.range(of: #"-[A-Za-z0-9]{2,15}$"#, options: .regularExpression) else { return nil }
        let t = name[r].dropFirst().lowercased()
        return ["dl", "rip", "ray", "hd", "ma"].contains(t) ? nil : t
    }
}
