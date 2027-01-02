import SwiftUI
import CoreText

/// A subtitle file that an add-on offers.
struct OuterSubtitle: Identifiable, Hashable {
    var id: String { url.absoluteString }
    let url: URL
    let language: String        // "he"
    let name: String?
    let addon: String
    var release: String?        // all that was said about it: mostly the name of the file it was made for
}

enum Language {
    private static let known = ["heb": "he", "iw": "he", "hebrew": "he", "עברית": "he", "eng": "en", "english": "en", "ara": "ar", "arabic": "ar", "rus": "ru", "russian": "ru",
                                "fre": "fr", "fra": "fr", "spa": "es", "ger": "de", "deu": "de", "ita": "it", "por": "pt", "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh"]
    static func code(_ s: String) -> String {
        let l = s.lowercased().trimmingCharacters(in: .whitespaces)
        if let k = known[l] { return k }
        let short = String(l.prefix { $0.isLetter })
        return known[short] ?? (short.count >= 2 ? short : l)
    }
    /// One code for each language, whoever wrote it.
    static func plain(_ s: String) -> String {
        let c = code(s)
        return ["cn": "zh", "yue": "zh", "cmn": "zh", "nb": "no", "nn": "no", "nob": "no", "nor": "no", "tl": "fil", "hin": "hi", "tur": "tr", "pol": "pl", "dut": "nl", "nld": "nl",
                "swe": "sv", "dan": "da", "fin": "fi", "tha": "th", "ukr": "uk", "cze": "cs", "ces": "cs", "hun": "hu", "gre": "el", "ell": "el", "ind": "id", "vie": "vi", "rum": "ro", "ron": "ro"][c] ?? c
    }
    static func name(_ code: String) -> String {
        guard !code.isEmpty, code != "und" else { return "לא ידוע" }
        return Locale(identifier: "he").localizedString(forLanguageCode: code) ?? code
    }
}

struct Cue: Equatable {
    let from: Double
    let to: Double
    let text: String
    /// It asks to stand at the head of the picture, since something else is written at its foot.
    var top = false
}

/// Reads SRT, VTT and ASS. Hebrew files from before Unicode are recognised too.
enum SubtitleFile {
    /// The words, or why there are none.
    static func load(_ url: URL) async -> (cues: [Cue], trouble: String?) {
        var trouble = "אין תשובה מהשרת"
        // Some servers answer only to a browser.
        for agent in [nil, "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"] {
            var r = URLRequest(url: url, timeoutInterval: 25)
            if let agent { r.setValue(agent, forHTTPHeaderField: "User-Agent") }
            guard let (d, resp) = try? await URLSession.shared.data(for: r) else { continue }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(code) else { trouble = "השרת ענה \(code)"; continue }
            guard !d.isEmpty, d.count < 12_000_000 else { trouble = "הקובץ ריק"; continue }
            let cues = await Task.detached { parse(text(opened(d))) }.value
            if !cues.isEmpty { return (cues, nil) }
            trouble = d.starts(with: Array("<".utf8)) || d.starts(with: Array("{\"".utf8)) ? "השרת לא החזיר קובץ כתוביות" : "סוג קובץ לא מוכר"
        }
        return ([], trouble)
    }

    /// Subtitles often come packed.
    static func opened(_ d: Data) -> Data {
        let b = [UInt8](d)
        if b.count > 18, b[0] == 0x1F, b[1] == 0x8B {
            var i = 10
            if b[3] & 4 != 0 { i += 2 + Int(b[10]) + Int(b[11]) << 8 }
            for bit in [UInt8(8), 16] where b[3] & bit != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 }
            if b[3] & 2 != 0 { i += 2 }
            return i < b.count - 8 ? inflated(Data(b[i..<(b.count - 8)])) ?? d : d
        }
        guard b.count > 22, b[0] == 0x50, b[1] == 0x4B else { return d }
        func n(_ at: Int, _ size: Int) -> Int { at + size <= b.count ? (0..<size).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) } : 0 }
        // The list at the end of the archive knows the true sizes.
        guard let end = stride(from: b.count - 22, through: max(0, b.count - 66000), by: -1).first(where: { n($0, 4) == 0x06054B50 }) else { return d }
        var at = n(end + 16, 4)
        for _ in 0..<min(200, n(end + 10, 2)) where n(at, 4) == 0x02014B50 {
            let method = n(at + 10, 2), size = n(at + 20, 4), long = n(at + 28, 2), head = n(at + 42, 4)
            let name = at + 46 + long <= b.count ? String(decoding: b[(at + 46)..<(at + 46 + long)], as: UTF8.self).lowercased() : ""
            at += 46 + long + n(at + 30, 2) + n(at + 32, 2)
            guard ["srt", "vtt", "ass", "ssa", "sub"].contains((name as NSString).pathExtension) else { continue }
            let from = head + 30 + n(head + 26, 2) + n(head + 28, 2)
            guard size > 0, from + size <= b.count else { continue }
            let part = Data(b[from..<(from + size)])
            if method == 0 { return part }
            if method == 8, let out = inflated(part) { return out }
        }
        return d
    }
    private static func inflated(_ d: Data) -> Data? { try? (d as NSData).decompressed(using: .zlib) as Data }

    static func text(_ d: Data) -> String {
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]), let s = String(data: d, encoding: .utf16) { return s }
        if let s = String(data: d, encoding: .utf8) { return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }
        let hebrew = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsHebrew.rawValue)))
        return String(data: d, encoding: hebrew) ?? String(decoding: d, as: UTF8.self)
    }

    static func parse(_ raw: String) -> [Cue] {
        let s = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let cues = s.contains("[Events]") ? ass(s) : s.contains("-->") ? srt(s) : frames(s)
        return sided(cues.map(plain).filter { !$0.text.isEmpty && $0.to > $0.from }.sorted { $0.from < $1.from })
    }

    /// Add-ons and sites write themselves into the file: their name, the name of the file, an address. That is not said in the film.
    private static func plain(_ c: Cue) -> Cue {
        let noise = #"(?i)opensubtitles|\bWEBVTT\b|\.(srt|vtt|ass|sub|mkv|mp4)\b|https?://|www\.|\b[a-z0-9-]+\.(com|org|net|co\.il|tv|info)\b|^\s*(=>|>>)|(1080|2160|720)p.*(web|blu|x26|h\.?26)|\bsubtitles? by\b|synced? (and|&) correct"#
        let lines = c.text.split(separator: "\n").filter { $0.range(of: noise, options: .regularExpression) == nil }
        return Cue(from: c.from, to: c.to, text: lines.joined(separator: "\n"), top: c.top)
    }

    /// "01:02:03,450", "02:03.450", "1:02:03.45"
    private static func time(_ s: Substring) -> Double? {
        let p = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
        guard (2...3).contains(p.count), !p.contains(where: { $0 == nil }) else { return nil }
        return p.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\{\\?[^}]*\}|</?[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&quot;", with: "\"")
            .split(separator: "\n").map { $0.replacingOccurrences(of: "[\u{200E}\u{200F}\u{202A}-\u{202E}\u{2066}-\u{2069}]", with: "", options: .regularExpression).replacingOccurrences(of: "[\\s\u{00A0}\u{2000}-\u{200B}\u{202F}\u{3000}\u{FEFF}]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static let marks = CharacterSet(charactersIn: ".,!?:;\u{2026}"), dashes = CharacterSet(charactersIn: "-\u{2013}\u{2014}")

    /// Many Hebrew files were written for players that only know left to right: what ends the sentence stands before it, and the dash
    /// that opens it stands after it. In Hebrew no line opens with a full stop, a comma, a question mark or three dots: they belong at its end.
    /// Only the dashes need the whole file to tell, since "אני לא-" may be right.
    static func sided(_ cues: [Cue]) -> [Cue] {
        var before = 0, after = 0, dashBefore = 0, dashAfter = 0
        for c in cues {
            for l in c.text.split(separator: "\n") where rightToLeft(String(l)) {
                let p = parts(String(l))
                if !p.head.isEmpty && !dots(p.head) { before += 1 }
                if !p.tail.isEmpty && !dots(p.tail) { after += 1 }
                if p.dashHead { dashBefore += 1 }
                if p.dashTail { dashAfter += 1 }
            }
        }
        let turned = before >= 2 && before > after, dashTurned = turned && dashAfter > dashBefore
        return cues.map { c in
            let lines = c.text.split(separator: "\n").map { hug(straight(String($0), turned: turned, dashTurned: dashTurned)) }
            return Cue(from: c.from, to: c.to, text: lines.joined(separator: "\n"), top: c.top)
        }
    }

    /// A dash stands at its first word.
    private static func hug(_ l: String) -> String { l.replacingOccurrences(of: #"^([-\x{2013}\x{2014}])\s+"#, with: "$1", options: .regularExpression) }

    /// Words that come one by one from inside the video, with no file to learn from.
    static func spoken(_ s: String) -> String {
        plain(Cue(from: 0, to: 1, text: clean(s))).text.split(separator: "\n").map { hug(straight(String($0))) }.joined(separator: "\n")
    }

    private static func dots(_ s: String) -> Bool { s == "\u{2026}" || (s.count > 1 && s.allSatisfy { $0 == "." }) }

    /// "- ?מה קורה..." → a dash, "?", the words, "..."
    private static func parts(_ line: String) -> (dashHead: Bool, head: String, words: String, tail: String, dashTail: Bool) {
        func within(_ c: Character, _ set: CharacterSet) -> Bool { c.unicodeScalars.allSatisfy(set.contains) }
        var s = Substring(line)
        let first = s.first.map { within($0, dashes) } ?? false
        if first { s = s.dropFirst().drop { $0 == " " } }
        let last = s.last.map { within($0, dashes) } ?? false
        if last { s = s.dropLast(); while s.last == " " { s = s.dropLast() } }
        let head = s.prefix { within($0, marks) }
        s = s.dropFirst(head.count).drop { $0 == " " }
        let tail = String(s.reversed().prefix { within($0, marks) }.reversed())
        s = s.dropLast(tail.count)
        return (first, String(head), s.trimmingCharacters(in: .whitespaces), tail, last)
    }

    static func straight(_ line: String, turned: Bool = false, dashTurned: Bool = false) -> String {
        guard rightToLeft(line) else { return line }
        let p = parts(line)
        guard !p.words.isEmpty else { return line }
        if p.words.first?.isNumber == true, p.head.last == "." { return line }        // ".22"
        var tail = p.tail, dashHead = p.dashHead, dashTail = p.dashTail
        if !p.head.isEmpty {
            // Marks on both sides: the one that ends the sentence stays, three dots beside it add nothing.
            tail = p.tail.isEmpty || dots(p.tail) ? String(p.head.reversed()) : dots(p.head) ? p.tail : p.tail + String(p.head.reversed())
        }
        if turned && dashTail && !dashHead && (dashTurned || line.hasSuffix(" -")) { dashHead = true; dashTail = false }
        if p.head.isEmpty && dashHead == p.dashHead { return line }
        return (dashHead ? "- " : "") + p.words + tail + (dashTail ? "-" : "")
    }
    static func rightToLeft(_ s: String) -> Bool { s.range(of: "[\\p{Hebrew}\\p{Arabic}]", options: .regularExpression) != nil }

    static let up = "\u{E008}"
    /// "{\an8}" in SRT, "line:10%" in VTT.
    static func high(_ text: String, _ more: String = "") -> Bool {
        if text.range(of: #"\{[^}]*\\(an[789]|a([567]|1[01])(?!\d))[^}]*\}"#, options: .regularExpression) != nil { return true }
        guard let r = more.range(of: #"\bline:-?[\d.]+%?"#, options: .regularExpression) else { return false }
        let w = more[r].dropFirst(5), n = Double(w.filter { $0 != "%" }) ?? 100
        return w.hasSuffix("%") ? n < 45 : (0...6).contains(n)
    }

    private static func srt(_ s: String) -> [Cue] {
        var out: [Cue] = [], now: (Double, Double)?, lines: [String] = [], more = ""
        func close() {
            if let n = now { out.append(Cue(from: n.0, to: n.1, text: clean(lines.joined(separator: "\n")), top: high(lines.joined(separator: "\n"), more))) }
            now = nil
            lines = []
        }
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if let arrow = line.range(of: "-->") {
                // The number, or the name, that stood above it was taken for a line of the one before.
                let apart = lines.count > 1 && lines[lines.count - 2].trimmingCharacters(in: .whitespaces).isEmpty
                if let last = lines.last, !last.isEmpty, apart || Int(last.trimmingCharacters(in: .whitespaces)) != nil { lines.removeLast() }
                close()
                let end = line[arrow.upperBound...].drop { $0 == " " }.prefix { $0 != " " }
                if let a = time(line[..<arrow.lowerBound]), let b = time(end) { now = (a, b); more = String(line[arrow.upperBound...]) }
            } else if now != nil {
                lines.append(String(line))
            }
        }
        close()
        return out
    }

    /// "{100}{160}words|more words": counted in frames.
    private static func frames(_ s: String) -> [Cue] {
        var rate = 23.976
        return s.split(separator: "\n").compactMap { line -> Cue? in
            let p = line.split(separator: "}", maxSplits: 2, omittingEmptySubsequences: false)
            guard p.count == 3, let a = Double(p[0].dropFirst()), let b = Double(p[1].dropFirst()) else { return nil }
            if a <= 1, let r = Double(p[2].trimmingCharacters(in: .whitespaces)), r > 10 { rate = r; return nil }
            return Cue(from: a / rate, to: b / rate, text: clean(p[2].replacingOccurrences(of: "|", with: "\n")))
        }
    }

    private static func ass(_ s: String) -> [Cue] {
        var order = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"], events = false, out: [Cue] = []
        // The place may be written in the style, in the line itself, or as a point on the picture.
        var tall = 288.0, shape: [String] = [], above = Set<String>()
        for line in s.split(separator: "\n") {
            if line.hasPrefix("PlayResY:") { tall = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces)) ?? tall }
            if !events, line.hasPrefix("Format:") { shape = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
            if !events, line.hasPrefix("Style:"), let n = shape.firstIndex(of: "name"), let a = shape.firstIndex(of: "alignment") {
                let p = line.dropFirst(6).split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if p.count > max(n, a), ["7", "8", "9"].contains(p[a]) { above.insert(p[n]) }
            }
            if line.hasPrefix("[") { events = line.hasPrefix("[Events]"); continue }
            guard events else { continue }
            if line.hasPrefix("Format:") {
                order = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            } else if line.hasPrefix("Dialogue:"), let a = order.firstIndex(of: "start"), let b = order.firstIndex(of: "end") {
                let p = line.dropFirst(9).split(separator: ",", maxSplits: max(0, order.count - 1), omittingEmptySubsequences: false)
                guard p.count == order.count, let from = time(p[a]), let to = time(p[b]), let text = p.last else { continue }
                // Drawings are not words.
                if text.range(of: #"\\p[1-9]"#, options: .regularExpression) != nil { continue }
                let said = String(text)
                var top = false
                if let r = said.range(of: #"\\(pos|move)\(\s*[-\d.]+\s*,\s*[-\d.]+"#, options: .regularExpression), let y = said[r].split(separator: ",").last.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }) { top = y < tall * 0.4 }
                else if said.range(of: #"\\an\d"#, options: .regularExpression) != nil { top = high(said) }
                else if let i = order.firstIndex(of: "style") { top = above.contains(p[i].trimmingCharacters(in: .whitespaces)) }
                out.append(Cue(from: from, to: to, text: clean(text.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")), top: top))
            }
        }
        return out
    }

    /// What is said at this moment. Several can be on together.
    static func at(_ t: Double, in cues: [Cue], top: Bool = false) -> String {
        var low = 0, high = cues.count
        while low < high { let m = (low + high) / 2; if cues[m].from <= t { low = m + 1 } else { high = m } }
        return cues[max(0, low - 6)..<low].filter { $0.to > t && $0.top == top }.map(\.text).joined(separator: "\n")
    }
}

/// How the subtitles look. The same choices are handed to mpv for the ones inside the video.
struct SubtitleStyle: Codable, Equatable {
    var size = 1.0              // 0.6 ... 2
    var color = 0               // of colors
    var back = 0.0              // how dark the box behind the words is
    var height = 0.06           // how far from the bottom, of the screen
    var pip: Double?            // the size in the floating window, which has a measure of its own
    var bold: Bool?
    var light: Double?          // 0.3 ... 1: in a dark room, and over HDR, white is too much
    var outline: Double?        // 0 ... 2, how strong the dark edge is
    var shade: Double?          // 0 ... 1, the soft shadow around the words. nil: as it goes with the edge
    var face: String?           // of faces
    var weight: Int?            // 0 plain, 1 bold, 2 heavy
    static let usualPip = 1.3

    static var faces: [(id: String, name: String)] { usual + (OwnFont.there ? [(id: "mine", name: "שלי")] : []) }
    private static let usual: [(id: String, name: String)] = [("clean", "נקי"), ("arial", "Arial"), ("apple", "Apple"), ("heebo", "Heebo"), ("rubik", "Rubik")]
    static let weights = ["רגיל", "מודגש", "עבה"]
    /// The usual one: plain letters with a hair of an edge, as on the streaming services.
    var letters: String { face == "mine" && !OwnFont.there ? "clean" : face ?? "clean" }
    /// Plain letters take a hair of an edge, and no shade.
    var thin: Bool { letters == "clean" || letters == "mine" }
    /// How many weights there are of it.
    var weights: Int { letters == "mine" ? 1 : letters == "arial" ? 2 : 3 }
    /// Arial has only two.
    var strength: Int { min(weight ?? (bold == true ? 2 : letters == "clean" ? 0 : 1), weights - 1) }
    private static let ours: Void = {
        for u in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] { CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil) }
    }()
    func font(_ points: Double) -> UIFont {
        _ = Self.ours
        let system = UIFont.systemFont(ofSize: points, weight: [.semibold, .bold, .heavy][strength])
        switch letters {
        case "arial":
            // The Hebrew letters of Arial are a file of their own on the phone.
            let d = UIFontDescriptor(fontAttributes: [.name: strength == 0 ? "ArialMT" : "Arial-BoldMT",
                                                      .cascadeList: [UIFontDescriptor(fontAttributes: [.name: strength == 0 ? "ArialHebrew" : "ArialHebrew-Bold"])]])
            return UIFont(descriptor: d, size: points)
        case "clean": return strength == 0 ? UIFont(name: "PopcornWords", size: points) ?? system : UIFont(name: ["Heebo-Bold", "Heebo-Black"][strength - 1], size: points) ?? system
        case "mine": return OwnFont.font(points) ?? UIFont(name: "PopcornWords", size: points) ?? system
        case "heebo": return UIFont(name: ["Heebo-Regular", "Heebo-Bold", "Heebo-Black"][strength], size: points) ?? system
        case "rubik": return UIFont(name: ["Rubik-Regular", "Rubik-Bold", "Rubik-Black"][strength], size: points) ?? system
        default: return strength == 0 ? UIFont.systemFont(ofSize: points, weight: .medium) : system
        }
    }
    /// The color as it is shown, with its brightness.
    var tone: (hex: String, color: Color) {
        let c = Self.colors[min(max(0, color), Self.colors.count - 1)], k = light ?? 1, n = Int(c.hex.dropFirst(), radix: 16) ?? 0xFFFFFF
        let rgb = [16, 8, 0].map { Double(n >> $0 & 255) * k }
        return (String(format: "#%02X%02X%02X", Int(rgb[0]), Int(rgb[1]), Int(rgb[2])), Color(red: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255))
    }
    static let colors: [(name: String, hex: String, color: Color)] = [("לבן", "#FFFFFF", .white), ("צהוב", "#FFE14D", Color(red: 1, green: 0.88, blue: 0.3)),
                                                                     ("אפור", "#C8C8C8", Color(white: 0.78)), ("תכלת", "#8FE3FF", Color(red: 0.56, green: 0.89, blue: 1))]
    /// What the shadow is now, also when it was never set.
    var shadow: Double { shade ?? (thin ? 0.15 : 0.4) * min(1, outline ?? 1) }

    /// Ready looks. Where the words stand, and how large they are in the floating window, stays as it was.
    enum Look: String, CaseIterable, Identifiable {
        case classic, cinema, minimal, own
        var id: String { rawValue }
        var name: String { switch self { case .classic: "קלאסי"; case .cinema: "קולנועי"; case .minimal: "מינימליסטי"; case .own: "מותאם" } }
        fileprivate static let ownKey = "subtitleOwn"
    }
    func with(_ l: Look) -> SubtitleStyle {
        var s = self
        func put(_ size: Double, _ face: String, _ weight: Int, _ color: Int, _ outline: Double, _ shade: Double) { s.size = size; s.face = face; s.weight = weight; s.bold = nil; s.color = color; s.outline = outline; s.shade = shade; s.back = 0; s.light = nil }
        switch l {
        case .classic: put(1.1, "heebo", 1, 0, 1.3, 0.5)
        case .cinema: put(1.05, OwnFont.there ? "mine" : "clean", 0, 0, 1, 0.15)
        case .minimal: put(0.9, "arial", 0, 2, 0.3, 0.35)
        case .own: if let d = UserDefaults.standard.data(forKey: Look.ownKey), let o = try? JSONDecoder().decode(SubtitleStyle.self, from: d) { s = o; s.height = height; s.pip = pip }
        }
        return s
    }
    /// Which of the ready ones this is.
    var ready: Look { [Look.classic, .cinema, .minimal].first { with($0) == self } ?? .own }
    func keepOwn() { if ready == .own, let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Look.ownKey) } }

    private static let key = "subtitleStyle"
    static var saved: SubtitleStyle {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SubtitleStyle.self, from: $0) } ?? .init() }
        set { if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: key) } }
    }
}

/// A font the owner has on the phone. It stays here and on the paired TV: it isn't part of the app, and not of the backup.
@MainActor enum OwnFont {
    enum Trouble: LocalizedError {
        case strange, large, mute
        var errorDescription: String? {
            switch self {
            case .strange: "זה לא קובץ גופן. צריך קובץ ttf או otf. אם קיבלת zip, לחיצה עליו בקבצים פותחת אותו."
            case .large: "הקובץ גדול מדי, עד 2 מגה."
            case .mute: "אין בגופן הזה אותיות בעברית."
            }
        }
    }
    nonisolated private static var place: URL { URL.applicationSupportDirectory.appending(path: "words-mine.font") }
    nonisolated(unsafe) private static var made: CTFontDescriptor?
    nonisolated(unsafe) private static var looked = false
    nonisolated private static func descriptor() -> CTFontDescriptor? {
        if !looked { looked = true; made = (try? Data(contentsOf: place)).flatMap { CTFontManagerCreateFontDescriptorFromData($0 as CFData) } }
        return made
    }
    nonisolated static var there: Bool { descriptor() != nil }
    nonisolated static var data: Data? { try? Data(contentsOf: place) }
    nonisolated static var name: String { descriptor().flatMap { CTFontDescriptorCopyAttribute($0, kCTFontDisplayNameAttribute) as? String } ?? "" }
    /// What is missing in it, often digits and English, comes from ours.
    nonisolated static func font(_ points: Double) -> UIFont? {
        guard let d = descriptor() else { return nil }
        let more = [kCTFontCascadeListAttribute: [CTFontDescriptorCreateWithNameAndSize("PopcornWords" as CFString, 0)]] as CFDictionary
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(d, more), points, nil) as UIFont
    }
    static func take(_ u: URL) throws {
        let open = u.startAccessingSecurityScopedResource()
        defer { if open { u.stopAccessingSecurityScopedResource() } }
        let d = try Data(contentsOf: u)
        guard d.count < 2_000_000 else { throw Trouble.large }
        guard let f = CTFontManagerCreateFontDescriptorFromData(d as CFData) else { throw Trouble.strange }
        var letter: [UniChar] = [0x5D0], glyph: [CGGlyph] = [0]
        guard CTFontGetGlyphsForCharacters(CTFontCreateWithFontDescriptor(f, 20, nil), &letter, &glyph, 1) else { throw Trouble.mute }
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try d.write(to: place, options: .atomic)
        var v = place, r = URLResourceValues(); r.isExcludedFromBackup = true; try? v.setResourceValues(r)
        made = f; looked = true
        told()
    }
    static func drop() { try? FileManager.default.removeItem(at: place); made = nil; looked = true; told() }
    private static func told() { UserDefaults.standard.set(true, forKey: "font.untold"); TVLink.shared.wishes() }
}

private struct WordsEdge: ViewModifier {
    let edge: Double, thin: Bool, shade: Double?
    func body(content: Content) -> some View {
        let first: Double = min(1, (thin ? 1.0 : 0.9) * edge), second: Double = min(1, (thin ? 0.9 : 0.6) * edge)
        let usual: Double = (thin ? 0.15 : 0.4) * min(1, edge), soft: Double = shade.map { $0 * 0.95 } ?? usual, wide: Double = shade.map { 3 + 4 * $0 } ?? 5 * edge
        return content
            .shadow(color: .black.opacity(first), radius: (thin ? 0.5 : 0.8) * edge)
            .shadow(color: .black.opacity(second), radius: (thin ? 0.6 : 1.2) * edge)
            .shadow(color: .black.opacity(soft), radius: wide, y: 1)
    }
}

struct SubtitleText: View {
    let text: String
    let style: SubtitleStyle
    let screen: CGSize
    var tight = false           // beside a menu: rather smaller than on more lines
    private var edge: Double { style.outline ?? 1 }

    var body: some View {
        if !text.isEmpty {
            // A line with Hebrew in it runs from right to left, also when it opens with a name in English.
            Text(text.split(separator: "\n").map { (SubtitleFile.rightToLeft(String($0)) ? "\u{2067}" : "\u{2068}") + $0 + "\u{2069}" }.joined(separator: "\n"))
                .font(Font(style.font(max(16, min(screen.width, screen.height) * (Pad.on ? 0.046 : 0.0616)) * style.size) as CTFont))
                .foregroundStyle(style.tone.color)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .lineLimit(tight ? max(1, text.split(separator: "\n").count) : nil).minimumScaleFactor(tight ? 0.5 : 1)
                // A thin edge that is read on snow too, and a soft shade around it.
                .modifier(WordsEdge(edge: edge, thin: style.thin, shade: style.shade))
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(style.back)))
                .environment(\.layoutDirection, SubtitleFile.rightToLeft(text) ? .rightToLeft : .leftToRight)
                .padding(.horizontal, tight ? 4 : 24)
                .allowsHitTesting(false)
        }
    }
}
