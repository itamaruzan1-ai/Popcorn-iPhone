import Foundation

/// What the widgets show. The app writes it to the folder it shares with them; they only read.
struct Board: Codable {
    struct Title: Codable, Hashable, Identifiable {
        var id: String { "\(type):\(tmdb)" }
        var title: String
        var type: String            // movie / series
        var tmdb: Int
        var year: String?
        var poster: URL?
        // "pop-": another app of the same owner may write to the same folder.
        var tall: String { "pop-\(type)-\(tmdb).jpg" }
        var wide: String { "pop-wide-\(type)-\(tmdb).jpg" }
        var page: URL { URL(string: "popcorntv://title/\(type)/\(tmdb)")! }
    }
    /// Something to go on with.
    struct Going: Codable, Hashable, Identifiable {
        var id: String { title.id }
        var title: Title
        var season: Int?
        var episode: Int?
        var share: Double           // 0: the next episode, from its beginning
        var left: Int               // minutes
        var play: URL { URL(string: "popcorntv://play/\(title.type)/\(title.tmdb)" + (season.flatMap { s in episode.map { "?s=\(s)&e=\($0)" } } ?? ""))! }

        var line: String {
            let name = episode.map { e in (season ?? 1) > 1 ? "עונה \(season ?? 1) פרק \(e)" : "פרק \(e)" }
            let rest = share <= 0 ? (episode == nil ? nil : "הפרק הבא") : left <= 1 ? "נשארה דקה" : "נשארו \(left) דק׳"
            return [name, rest].compactMap { $0 }.joined(separator: " · ")
        }
    }
    struct Soon: Codable, Hashable, Identifiable {
        var id: String { title.id + day }
        var title: Title
        var day: String             // 2027-01-06, when it can be watched here
        var what: String            // "פרק 4", "עונה 3", "בבית"
    }

    var going: [Going] = []
    var tonight: [Title] = []
    var tonightDate: Date?
    var soon: [Soon] = []

    static let goingKind = "PopcornGoing", tonightKind = "PopcornTonight", soonKind = "PopcornSoon", ringKind = "PopcornRing"
    static func file(_ name: String) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedGroup.name)?.appendingPathComponent(name)
    }
    static func load() -> Board {
        guard let u = file("popcorn-board.json"), let d = try? Data(contentsOf: u), let b = try? JSONDecoder().decode(Board.self, from: d) else { return Board() }
        return b
    }
    func save() {
        guard let u = Self.file("popcorn-board.json"), let d = try? JSONEncoder().encode(self) else { return }
        try? d.write(to: u, options: .atomic)
    }

    // MARK: days

    static func date(_ day: String) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
    static func days(to day: String, from now: Date) -> Int? {
        let c = Calendar.current
        return date(day).flatMap { c.dateComponents([.day], from: c.startOfDay(for: now), to: $0).day }
    }
    /// "היום", "מחר", "בעוד יומיים", "ביום רביעי", "ב-6 בינואר"
    static func words(_ day: String, from now: Date) -> String {
        guard let n = days(to: day, from: now), let d = date(day) else { return "" }
        let c = Calendar.current.dateComponents([.weekday, .day, .month], from: d)
        switch n {
        case ...0: return "היום"
        case 1: return "מחר"
        case 2: return "בעוד יומיים"
        case 3...6: return "ביום " + ["ראשון", "שני", "שלישי", "רביעי", "חמישי", "שישי", "שבת"][(c.weekday ?? 1) - 1]
        case 7: return "בעוד שבוע"
        default:
            let months = ["ינואר", "פברואר", "מרץ", "אפריל", "מאי", "יוני", "יולי", "אוגוסט", "ספטמבר", "אוקטובר", "נובמבר", "דצמבר"]
            return "ב-\(c.day ?? 1) ב\(months[(c.month ?? 1) - 1])"
        }
    }
}
