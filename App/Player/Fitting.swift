import Foundation

/// Which file of words belongs to this very video. Sites send a message in place of the file when something went wrong there, and the same film
/// comes in many versions, each with other times.
enum WordsFit {
    /// nil: not the words of any film. Otherwise the more the better. `length` 0: not known yet.
    static func judge(_ cues: [Cue], language: String, length: Double) -> Double? {
        guard let end = cues.last?.to else { return nil }
        // A whole film with a few lines in it: a message, or only the songs.
        if cues.count < (length > 600 || length == 0 ? 15 : 3) { return nil }
        if language == "he" || language == "ar" {
            let range = language == "he" ? "[\\u05D0-\\u05EA]" : "[\\u0621-\\u064A]"
            let own = cues.filter { $0.text.range(of: range, options: .regularExpression) != nil }.count
            if Double(own) < Double(cues.count) * 0.3 { return nil }
        }
        guard length > 600 else { return 0 }
        let part = end / length
        // Later than the end of the film: a longer version, or another film. Long before it: only half.
        return part > 1.04 ? -8 : part < 0.6 ? -8 : part < 0.8 ? -1 : 2
    }

    /// What they are written in, by the letters and the commonest words. "": neither.
    static func tongue(_ cues: [Cue]) -> String {
        let some = cues.prefix(400)
        guard !some.isEmpty else { return "" }
        func part(_ p: String) -> Double { Double(some.filter { $0.text.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }.count) / Double(some.count) }
        if part("[\\u05D0-\\u05EA]") > 0.3 { return "he" }
        return part("\\b(the|you|and|what|is|it|that|i'm|don't)\\b") > 0.3 ? "en" : ""
    }
    /// The same words at the same times: one file under two names.
    static func print(_ cues: [Cue]) -> Int {
        var h = Hasher()
        for c in cues { h.combine(c.text); h.combine(Int((c.from * 4).rounded())) }
        return h.finalize()
    }
    /// "4K WEB-DL": only what the name really tells.
    static func made(_ s: String?) -> String? {
        guard let s else { return nil }
        func has(_ p: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
        let lines = has("(2160p|\\b4k\\b|uhd)") ? "4K" : has("1080[pi]") ? "1080p" : has("720p") ? "720p" : nil
        let kind = has("remux") ? "Remux" : has("blu[ ._-]?ray|bd[ ._-]?rip|br[ ._-]?rip") ? "BluRay" : has("web[ ._-]?rip") ? "WEBRip" : has("web[ ._-]?dl|\\bweb\\b") ? "WEB-DL" : has("hdtv") ? "HDTV" : has("dvd") ? "DVD" : nil
        let all = [lines, kind].compactMap { $0 }.joined(separator: " ")
        return all.isEmpty ? nil : all
    }
    /// Pictures in a second, where a name says it.
    private static func rate(_ s: String) -> Double? {
        guard let r = s.range(of: "(23[.,]?97[0-9]?|24|25|29[.,]?97)(?=[ ._-]?fps)", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let n = Double(s[r].filter(\.isNumber).prefix(4)) ?? 0
        return n > 100 ? n / 100 : n
    }

    private static func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    private static let kinds: [(String, Set<String>)] = [
        ("disc", ["bluray", "blu", "bdrip", "brrip", "bdremux", "remux", "uhd", "bd"]), ("web", ["web", "webrip", "webdl", "amzn", "nf", "dsnp", "hmax", "atvp", "max", "itunes"]),
        ("tv", ["hdtv", "pdtv", "dsr"]), ("dvd", ["dvdrip", "dvd", "dvdr"]), ("cam", ["cam", "hdcam", "ts", "telesync", "hdts"])]
    private static let cuts = ["extended", "unrated", "directors", "theatrical", "imax", "remastered", "uncut"]
    private static func kind(_ w: Set<String>) -> String? { kinds.first { !$0.1.isDisjoint(with: w) }?.0 }

    /// How much the name of the words is like the name of the video: the same release has the same times.
    static func alike(_ words: String?, _ video: String?) -> Double {
        guard let words, let video else { return 0 }
        let a = Self.words(words), b = Self.words((video as NSString).deletingPathExtension), x = Set(a), y = Set(b)
        guard a.count > 2, b.count > 2 else { return 0 }
        var s = 5 * Double(x.intersection(y).count) / Double(min(x.count, y.count))
        // Whoever made the release signs at its end.
        if let g = b.last, g.count > 2, Int(g) == nil, x.contains(g) { s += 5 }
        if let k = kind(x), let v = kind(y) { s += k == v ? 3 : -2 }
        for c in cuts where x.contains(c) != y.contains(c) { s -= 1.5 }
        if let f = rate(words), let g = rate(video) { s += abs(f - g) < 0.05 ? 1.5 : -4 }
        func part(_ l: [String]) -> String? { l.first { $0.range(of: #"^s\d{1,2}e\d{1,3}$"#, options: .regularExpression) != nil } }
        if let p = part(a), let q = part(b), p != q { s -= 20 }
        return s
    }
}
