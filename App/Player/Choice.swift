import SwiftUI

/// Which source starts by itself: what each add-on is good at, what the owner wants for a title, and whether a file is the right one.

enum AddonKind: String, Codable, CaseIterable {
    case collector      // AIOStreams: the best picture
    case telegram       // StreamGram: Israeli titles and Hebrew dubs
    case other
    var name: String { self == .collector ? "AIOStreams" : self == .telegram ? "StreamGram" : "תוסף אחר" }
}

extension Addon {
    /// By the name in its manifest, which stays when the shown name is changed. What the owner said comes first.
    var kind: AddonKind {
        if let role { return role }
        for t in [manifest, address.host, name].compactMap({ $0?.lowercased() }) {
            if t.contains("aiostreams") { return .collector }
            if t.contains("streamgram") || t.contains("telegram") { return .telegram }
        }
        return .other
    }
}

/// The owner's wish for one title. In a series it holds for all of it.
enum SourceRule: String, CaseIterable {
    case auto, collector, telegram, dub
    var name: String {
        switch self {
        case .auto: return "ברירת מחדל אוטומטית"
        case .collector: return "תמיד AIOStreams"
        case .telegram: return "תמיד StreamGram"
        case .dub: return "דיבוב עברי מטלגרם כשקיים"
        }
    }
}

@MainActor
final class RuleBook: ObservableObject {
    static let shared = RuleBook()
    @Published private var rules = UserDefaults.standard.dictionary(forKey: "sourceRules") as? [String: String] ?? [:]

    subscript(_ m: MediaMatch) -> SourceRule {
        get { rules[m.id].flatMap(SourceRule.init) ?? .auto }
        set {
            Door.forget(m.id)
            rules[m.id] = newValue.rawValue             // also "automatic", so that the TV hears that a wish was taken back
            UserDefaults.standard.set(rules, forKey: "sourceRules")
            TVLink.shared.wishes()
        }
    }
}

/// Through which door a title was reached. Whoever comes from the page of the dubbed ones wants it dubbed, and whoever finds the same film
/// among the cartoons wants the film itself. What was chosen by hand for a title is stronger than both.
@MainActor
enum Door {
    private static var dubbed: [String] {
        get { UserDefaults.standard.stringArray(forKey: "doors.dubbed") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "doors.dubbed") }
    }
    static func forget(_ id: String) { if dubbed.contains(id) { dubbed.removeAll { $0 == id } } }

    static func came(_ m: MediaMatch, by f: WatchFilter) {
        let rules = RuleBook.shared
        if f == .dubbed {
            guard rules[m] == .auto else { return }
            rules[m] = .dub
            dubbed.append(m.id)
        } else if dubbed.contains(m.id), f != .all || Taste.shared.progress(m) == nil {
            rules[m] = .auto            // on the first page a film that was begun goes on as it was
        }
    }
}

extension Prefs {
    static var mix: Bool { UserDefaults.standard.object(forKey: "dubOverPicture") as? Bool ?? true }
    static var smart: Bool { UserDefaults.standard.object(forKey: "smartSources") as? Bool ?? true }
    static var patience: Double { Double(UserDefaults.standard.object(forKey: "smartWait") as? Int ?? 8) }
    static var imax: Bool { UserDefaults.standard.object(forKey: "preferImax") as? Bool ?? true }
    static func leadKey(israeli: Bool, tv: Bool) -> String { "lead.\(israeli ? "il" : "abroad").\(tv ? "tv" : "movie")" }
    static func lead(israeli: Bool, tv: Bool) -> AddonKind {
        UserDefaults.standard.string(forKey: leadKey(israeli: israeli, tv: tv)).flatMap(AddonKind.init) ?? (israeli ? .telegram : .collector)
    }
}

/// Sources that are tried together, before those of the next step.
struct Step: Equatable {
    let from: Set<String>       // add-ons
    var dub = false             // only what is dubbed to Hebrew

    static func plan(_ addons: [(id: String, kind: AddonKind)], rule: SourceRule, israeli: Bool, tv: Bool, hand: (from: String, dub: Bool)?) -> [Step] {
        func of(_ k: AddonKind) -> Set<String> { Set(addons.filter { $0.kind == k }.map(\.id)) }
        var steps: [Step] = []
        // What was chosen by hand goes on in the next episodes.
        if let hand { steps.append(Step(from: [hand.from], dub: hand.dub)) }
        if Prefs.smart {
            if rule == .dub { steps.append(Step(from: of(.telegram), dub: true)) }
            let lead = rule == .collector ? .collector : rule == .telegram ? .telegram : Prefs.lead(israeli: israeli, tv: tv)
            steps += [Step(from: of(lead)), Step(from: of(lead == .telegram ? .collector : .telegram))]
            steps += addons.filter { $0.kind == .other }.map { Step(from: [$0.id]) }
        } else { steps += addons.map { Step(from: [$0.id]) } }
        return steps.filter { !$0.from.isEmpty }
    }
}

/// What a file's name says about which film or episode it is.
enum Naming {
    enum Verdict: Int { case wrong, unclear, right }

    private static func groups(_ p: String, _ s: String) -> [String?]? {
        guard let r = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }

    /// Only letters and digits, with single spaces, also around it.
    static func plain(_ s: String) -> String {
        var t = ""
        for u in s.lowercased().unicodeScalars where !"'’׳\"״`".unicodeScalars.contains(u) && !(0x0591...0x05C7).contains(u.value) {
            t.unicodeScalars.append(CharacterSet.alphanumerics.contains(u) ? u : " ")
        }
        return " " + t.split(separator: " ").joined(separator: " ") + " "
    }

    /// S01E01, S01E01-E03, 1x01, עונה 1 פרק 1, ע1פ1.
    static func episode(in name: String) -> (season: Int?, episodes: ClosedRange<Int>)? {
        let s = name.replacingOccurrences(of: "[_.]", with: " ", options: .regularExpression)
        func n(_ v: String?) -> Int? { v.flatMap(Int.init) }
        func range(_ a: Int, _ b: Int?) -> ClosedRange<Int> { b.map { $0 > a ? a...$0 : a...a } ?? a...a }
        if let g = groups(#"(?<![a-z0-9])s(\d{1,2})[ -]*e(\d{1,3})(?:[ -]*e(\d{1,3})|-(\d{1,3})(?![0-9p]))?"#, s), let e = n(g[2]) { return (n(g[1]), range(e, n(g[3]) ?? n(g[4]))) }
        if let g = groups(#"(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?![0-9])"#, s), let e = n(g[2]) { return (n(g[1]), e...e) }
        if let g = groups(#"(?:עונה|(?<![א-ת])ע)[ '׳]*(\d{1,2})[ ,-]*(?:פרק|פ)(?:ים)?[ '׳]*(\d{1,3})(?:-(\d{1,3})(?![0-9p]))?"#, s), let e = n(g[2]) { return (n(g[1]), range(e, n(g[3]))) }
        if let g = groups(#"פרק[ ]*(\d{1,3})(?![0-9p])"#, s) ?? groups(#"(?<![a-z0-9])(?:ep|episode) ?(\d{1,3})(?![0-9p])"#, s), let e = n(g[1]) { return (nil, e...e) }
        return nil
    }

    private static func season(in name: String) -> Int? {
        let s = name.replacingOccurrences(of: "[_.]", with: " ", options: .regularExpression)
        return groups(#"(?:עונה|season|(?<![a-z0-9])s) ?(\d{1,2})(?![0-9])"#, s).flatMap { $0[1] }.flatMap(Int.init)
    }

    static func check(_ file: String, names: [String], year: Int?, season: Int?, episode: Int?) -> Verdict {
        let text = plain(file), known = Set(names.map(plain)).filter { $0.count > 2 }, hit = known.first { text.contains($0) }
        if let season, let episode {
            guard let e = Self.episode(in: file) else { return Self.season(in: file).map { $0 != season } == true ? .wrong : .unclear }
            guard e.episodes.contains(episode), e.season == nil || e.season == season else { return .wrong }
            return hit != nil && (e.season != nil || season == 1) ? .right : .unclear
        }
        if let e = Self.episode(in: file), e.season != nil { return .wrong }
        // A year in the name of the film itself says nothing.
        let own = known.joined().split(separator: " ").compactMap { Int($0) }
        let years = text.split(separator: " ").compactMap { $0.count == 4 ? Int($0) : nil }.filter { (1920...2099).contains($0) && $0 != 1920 && !own.contains($0) }
        if let year, !years.isEmpty, !years.contains(where: { abs($0 - year) <= 1 }) { return .wrong }
        guard let hit else { return .unclear }
        // "Shrek 2" is not "Shrek".
        if years.isEmpty, known.allSatisfy({ !text.contains($0) || groups(NSRegularExpression.escapedPattern(for: $0) + #"([2-9]|ii|iii|iv) (?![01] )"#, text) != nil }) { return .wrong }
        _ = hit
        return .right
    }

    /// The right ones first, of them the sharpest, of those the largest.
    static func ordered(_ list: [Source]) -> [Source] {
        list.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            return (x.verdict.rawValue, x.facts.lines, x.bytes ?? 0, -a.offset) > (y.verdict.rawValue, y.facts.lines, y.bytes ?? 0, -b.offset)
        }.map(\.element)
    }
}
