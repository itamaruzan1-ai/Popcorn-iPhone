import Foundation
import Security

/// An add-on: the address of its manifest, and what the manifest says it gives.
struct Addon: Identifiable, Equatable {
    struct Resource: Codable, Equatable {
        let name: String
        var types: [String] = []
        var prefixes: [String] = []
    }
    let id: String
    var address: URL
    var name: String
    var version: String
    var resources: [Resource]
    var on = true
    var manifest: String? = nil         // the id in its manifest
    var logo: String? = nil
    var role: AddonKind? = nil          // what the owner said it is

    /// The first of these ids that the add-on knows.
    func pick(_ resource: String, type: String, from ids: [String]) -> String? {
        for r in resources where r.name == resource && (r.types.isEmpty || r.types.contains(type)) {
            if r.prefixes.isEmpty { return ids.first }
            if let hit = ids.first(where: { id in r.prefixes.contains { id.hasPrefix($0) } }) { return hit }
        }
        return nil
    }
    var gives: String {
        let names = Set(resources.map(\.name))
        return [names.contains("stream") ? "סרטונים" : nil, names.contains("subtitles") ? "כתוביות" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

/// One playable source of a title.
struct Source: Identifiable, Equatable {
    let id: String
    let addon: String
    let from: String            // the id of the add-on
    let kind: AddonKind
    let url: URL
    let headers: [String: String]
    let title: String
    let detail: String
    let filename: String?
    let size: Int64?
    let hash: String?
    let group: String?          // sources of one release, for the next episode
    let subtitles: [OuterSubtitle]
    let facts: Facts
    var verdict = Naming.Verdict.right      // is it this film, this episode

    var bytes: Int64? { size ?? facts.bytes }
    /// A download: it is on this phone only.
    var isLocal: Bool { url.isFileURL }
    /// The line that names the file.
    var file: String {
        if let filename { return filename }
        let lines = detail.split(separator: "\n").map(String.init)
        return lines.first { $0.range(of: Facts.video, options: [.regularExpression, .caseInsensitive]) != nil } ?? lines.first ?? title
    }

    /// What the names tell about the picture and the sound.
    struct Facts: Equatable {
        var lines = 0
        var hdr: String?
        var codec: String?
        var sound: String?
        var tongues = Set<String>()     // languages it names, "*" for several
        var slow = false                // not on the server yet
        var imax = false
        var enhanced = false            // "IMAX Enhanced", a sign of its own
        var dub = false                 // to Hebrew
        var bytes: Int64?               // as it is written there
        var fake = false                // a message that looks like a source
        var seeds: Int?                 // how many share it, when the add-on says so

        static let video = #"\.(mkv|mp4|avi|m4v|mov|ts|m2ts|wmv|webm|mpg)\b"#

        init(_ said: String) {
            let text = said.replacingOccurrences(of: "_", with: " ")
            func has(_ p: String) -> Bool { text.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
            lines = has(#"\b(2160p?|4k|uhd)\b"#) ? 2160 : has(#"\b1440p?\b"#) ? 1440 : has(#"\b(1080[pi]?|fhd)\b"#) ? 1080 : has(#"\b720p?\b"#) ? 720 : has(#"\b(576|480|360)p?\b"#) ? 480 : 0
            hdr = has(#"\b(dv|dovi|dolby[ .]?vision)\b"#) ? "Dolby Vision" : has(#"\bhdr10(\+|plus)"#) ? "HDR10+" : has(#"\bhdr"#) ? "HDR" : nil
            codec = has(#"\bav1\b"#) ? "AV1" : has(#"\b(hevc|[hx][ .]?265)\b"#) ? "HEVC" : has(#"\b(avc|[hx][ .]?264)\b"#) ? "H.264" : nil
            sound = has(#"\batmos\b"#) ? "Atmos" : has(#"\btrue[ .-]?hd\b"#) ? "TrueHD" : has(#"\bdts[ .-]?hd[ .-]?m"#) ? "DTS-HD MA" : has(#"\bdts"#) ? "DTS" : has(#"\b(ddp|dd\+|e-?ac-?3)"#) ? "DD+" : nil
            imax = has(#"\bimax\b"#)
            enhanced = has(#"\bimax[ ._-]*enhanced\b"#)
            if let r = text.range(of: "[👤👥🌱]\u{FE0F}?\\s*[0-9]+", options: .regularExpression) { seeds = Int(text[r].filter { $0.isASCII && $0.isNumber }) }
            slow = has("uncached|⏳|⬇|\\bdownload\\b|not ready")
            dub = has("מדובב|דיבוב לעברית|דיבוב עברי|דובר עברית|heb(rew)?[ .-]?dub|dub(bed)?[ .-]?heb") && !has("(לא|אינו|ללא) (מדובב|דיבוב)")
            if let r = text.range(of: #"[0-9]+([.,][0-9]+)?\s*(TB|GB|MB|GiB|MiB|ג["״]ב|מ["״]ב)(?![A-Za-z])"#, options: [.regularExpression, .caseInsensitive]) {
                let s = text[r].lowercased(), n = Double(s.prefix { $0.isNumber || ".,".contains($0) }.replacingOccurrences(of: ",", with: ".")) ?? 0
                bytes = n > 0 ? Int64(n * (s.contains("t") ? 1e12 : s.contains("g") || s.contains("ג") ? 1e9 : 1e6)) : nil
            }
            fake = lines == 0 && bytes == nil && !has(Self.video)
                && has(#"❌|🚫|⛔|⚠|\b(error|failed|expired|invalid|unauthorized|forbidden|rate ?limit(ed)?|not (available|found|configured)|no (streams|results|sources)|unavailable|tutorial|guide|configure|install|subscribe|donate)\b|שגיאה|הדרכה|מדריך|לא נמצא|לא זמין|אין תוצאות|פג תוקף|הרשמה"#)
            if dub { tongues.insert("he") }
            // Words on the screen are not the sound.
            let sound = text.replacingOccurrences(of: #"\b(hebrew|heb|english|eng|russian|rus|arabic)[ .-]?sub[a-z]*"#, with: "", options: [.regularExpression, .caseInsensitive])
            for (flag, code) in Self.flags where text.contains(flag) { tongues.insert(code) }
            for (words, code) in Self.words where sound.range(of: "\\b(\(words))\\b", options: [.regularExpression, .caseInsensitive]) != nil { tongues.insert(code) }
            if has("\\p{Cyrillic}{3}") { tongues.insert("ru") }
            if has(#"\b(multi|dual)([ ._-]?audio)?\b"#) { tongues.insert("*") }
        }
        private static let flags = ["🇷🇺": "ru", "🇬🇧": "en", "🇺🇸": "en", "🇦🇺": "en", "🇨🇦": "en", "🇫🇷": "fr", "🇮🇹": "it", "🇪🇸": "es", "🇲🇽": "es", "🇩🇪": "de", "🇵🇱": "pl", "🇧🇷": "pt", "🇵🇹": "pt",
                                    "🇮🇳": "hi", "🇺🇦": "uk", "🇮🇱": "he", "🇯🇵": "ja", "🇰🇷": "ko", "🇨🇳": "zh", "🇹🇼": "zh", "🇹🇷": "tr", "🇸🇦": "ar", "🇨🇿": "cs", "🇭🇺": "hu"]
        private static let words = ["russian|rus|1x ?bet|lost ?film|hd ?rezka|rezka|new ?studio|ru ?dub|jaskier|alex ?film|cold ?film|baibako|kubik v kube|red ?head ?sound|le-?production|tvshows ?studio|idea ?film|kerob|mvo|dvo|megapeer|rutor|rutracker|kinozal|nnm-?club|selezen|seriya|d[ab] rus|dub ?rus": "ru", "english|eng": "en", "french|truefrench|vff|vfq|vostfr": "fr", "italian|ita": "it", "spanish|castellano|latino|esp": "es", "german|ger": "de",
                                    "polish|dubbing pl|lektor": "pl", "hindi|tamil|telugu": "hi", "ukrainian|ukr": "uk", "hebrew|heb": "he", "japanese|jpn": "ja", "korean|kor": "ko", "turkish|tur": "tr", "portuguese|dublado": "pt"]
        var quality: String? { lines == 0 ? nil : lines == 2160 ? "4K" : "\(lines)p" }
    }

    /// What Apple's own player opens. It brings the floating window and AirPlay; everything else goes to mpv.
    var isApple: Bool {
        let name = (filename ?? url.lastPathComponent).lowercased()
        return ["mp4", "m4v", "mov", "m3u8"].contains((name as NSString).pathExtension) || url.pathExtension.lowercased() == "m3u8"
    }
    var sizeText: String? { bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } }
}

extension Source {
    /// The one that played on the TV.
    @MainActor static func sent(_ o: [String: Any]) -> Source? {
        guard let url = (o["url"] as? String).flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        func text(_ k: String) -> String? { (o[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let a = AddonStore.shared.addons.first { $0.id == text("from") }, name = text("name") ?? "", detail = text("detail") ?? "", file = text("file")
        return Source(id: "tv#" + url.absoluteString, addon: text("addon") ?? a?.name ?? "הטלוויזיה", from: a?.id ?? "tv", kind: a?.kind ?? .other, url: url, headers: o["headers"] as? [String: String] ?? [:],
                      title: name, detail: detail, filename: file, size: (o["size"] as? NSNumber).flatMap { $0.int64Value > 0 ? $0.int64Value : nil }, hash: text("hash"), group: text("group"),
                      subtitles: [], facts: .init([name, detail, file ?? ""].joined(separator: " ")))
    }
}

/// The add-ons the owner put in, and what they answer. The app itself has none of its own.
@MainActor
final class AddonStore: ObservableObject {
    static let shared = AddonStore()
    @Published private(set) var addons: [Addon] = []

    private struct Saved: Codable {
        let id: String, address: String, name: String, version: String
        let resources: [Addon.Resource]
        let on: Bool
        var manifest: String?
        var logo: String?
        var role: AddonKind?
    }

    init() {
        guard let d = Vault.read(), let list = try? JSONDecoder().decode([Saved].self, from: d) else { return }
        addons = list.compactMap { s in
            URL(string: s.address).map { Addon(id: s.id, address: $0, name: s.name, version: s.version, resources: s.resources, on: s.on, manifest: s.manifest, logo: s.logo, role: s.role) }
        }
        if addons.contains(where: { $0.manifest == nil }) { Task { await refresh() } }
    }

    private func save() {
        let list = addons.map { Saved(id: $0.id, address: $0.address.absoluteString, name: $0.name, version: $0.version, resources: $0.resources, on: $0.on, manifest: $0.manifest, logo: $0.logo, role: $0.role) }
        if let d = try? JSONEncoder().encode(list) { Vault.write(d) }
    }

    enum Trouble: LocalizedError {
        case address, silent, empty
        var errorDescription: String? {
            switch self {
            case .address: return "זה לא נראה כמו קישור של תוסף"
            case .silent: return "התוסף לא ענה. כדאי לבדוק את הקישור ואת החיבור."
            case .empty: return "התוסף הזה לא נותן סרטונים או כתוביות"
            }
        }
    }

    /// Takes what people paste: stremio://, a page that ends in /configure, or the manifest itself.
    nonisolated static func manifest(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("stremio://") { s = "https://" + s.dropFirst(10) }
        guard var c = URLComponents(string: s), ["http", "https"].contains(c.scheme?.lowercased() ?? ""), c.host?.isEmpty == false else { return nil }
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/configure") { path.removeLast(10) }
        if !path.hasSuffix("/manifest.json") { path += "/manifest.json" }
        c.percentEncodedPath = path
        c.fragment = nil
        return c.url
    }

    func add(_ text: String) async throws {
        guard let url = Self.manifest(text) else { throw Trouble.address }
        var new = try await Self.read(url)
        if let i = addons.firstIndex(where: { $0.address == url }) { new.role = addons[i].role; addons[i] = new } else { addons.append(new) }
        save()
    }

    /// From the owner's other device: the same add-ons, in the same order. What doesn't answer now is taken as it was there.
    func take(_ list: [[String: Any]]) async {
        for o in list {
            guard let url = (o["address"] as? String).flatMap(Self.manifest), !addons.contains(where: { $0.address == url }) else { continue }
            guard var new = try? await Self.read(url) else { continue }
            new.on = o["on"] as? Bool ?? true
            new.role = (o["role"] as? String).flatMap(AddonKind.init)
            addons.append(new)
        }
        save()
    }

    /// Whether each answered the last time it was asked. What isn't here wasn't asked yet.
    @Published private(set) var answers: [String: Bool] = [:]

    /// The manifests may have changed since.
    func refresh() async {
        for a in addons {
            let read = try? await Self.read(a.address)
            answers[a.id] = read != nil
            guard var new = read, let i = addons.firstIndex(where: { $0.id == a.id }) else { continue }
            new.on = addons[i].on
            new.role = addons[i].role
            addons[i] = new
        }
        save()
    }

    func toggle(_ a: Addon) { if let i = addons.firstIndex(where: { $0.id == a.id }) { addons[i].on.toggle(); save() } }
    func call(_ a: Addon, _ role: AddonKind?) { if let i = addons.firstIndex(where: { $0.id == a.id }) { addons[i].role = role; save() } }
    func remove(at offsets: IndexSet) { addons.remove(atOffsets: offsets); save() }
    func move(from: IndexSet, to: Int) { addons.move(fromOffsets: from, toOffset: to); save() }

    nonisolated private static func json(_ url: URL, wait: Double) async -> [String: Any]? {
        var r = URLRequest(url: url, timeoutInterval: wait)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }

    nonisolated private static func read(_ url: URL) async throws -> Addon {
        guard let j = await json(url, wait: 20) else { throw Trouble.silent }
        let types = j["types"] as? [String] ?? [], prefixes = j["idPrefixes"] as? [String] ?? []
        let all = (j["resources"] as? [Any] ?? []).compactMap { r -> Addon.Resource? in
            if let name = r as? String { return .init(name: name, types: types, prefixes: prefixes) }
            guard let o = r as? [String: Any], let name = o["name"] as? String else { return nil }
            return .init(name: name, types: o["types"] as? [String] ?? types, prefixes: o["idPrefixes"] as? [String] ?? prefixes)
        }
        let mine = all.filter { ["stream", "subtitles"].contains($0.name) }
        guard !mine.isEmpty else { throw Trouble.empty }
        return Addon(id: url.absoluteString, address: url, name: j["name"] as? String ?? url.host() ?? "תוסף", version: j["version"] as? String ?? "", resources: mine, manifest: j["id"] as? String ?? "", logo: (j["logo"] as? String).flatMap { $0.hasPrefix("http") ? $0 : URL(string: $0, relativeTo: url)?.absoluteString })
    }

    /// …/manifest.json → …/stream/movie/tt123.json, keeping what stands after the question mark.
    nonisolated private static func address(_ a: Addon, _ parts: [String]) -> URL? {
        guard var c = URLComponents(url: a.address, resolvingAgainstBaseURL: false) else { return nil }
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-_.~=&%")
        let base = String(c.percentEncodedPath.dropLast("manifest.json".count))
        c.percentEncodedPath = base + parts.enumerated().map { i, p in
            i == 3 ? p : p.addingPercentEncoding(withAllowedCharacters: safe.subtracting(CharacterSet(charactersIn: "%=&"))) ?? p
        }.joined(separator: "/") + ".json"
        return c.url
    }

    struct Answer { let addon: Addon; let sources: [Source]; let torrents: Int; let failed: Bool }

    private var ahead: [String: (answer: Task<Answer, Never>, at: Date)] = [:]

    /// Asks already now for the episode that comes next.
    func warm(type: String, ids: [String]) {
        ahead = ahead.filter { Date().timeIntervalSince($0.value.at) < 600 }
        for a in addons where a.on {
            guard let id = a.pick("stream", type: type, from: ids), ahead[a.id + "|" + id] == nil else { continue }
            ahead[a.id + "|" + id] = (Task.detached { await Self.ask(a, type, id) }, Date())
        }
    }

    /// The same, for whoever wants to read the answers. They stay for the player.
    func early(type: String, ids: [String]) -> [Task<Answer, Never>] {
        warm(type: type, ids: ids)
        return addons.filter(\.on).compactMap { a in a.pick("stream", type: type, from: ids).flatMap { ahead[a.id + "|" + $0]?.answer } }
    }

    nonisolated private static func ask(_ a: Addon, _ type: String, _ id: String, wait: Double = 45) async -> Answer {
        guard let url = address(a, ["stream", type, id]), let j = await json(url, wait: wait) else {
            return Answer(addon: a, sources: [], torrents: 0, failed: true)
        }
        let list = j["streams"] as? [[String: Any]] ?? []
        let good = list.enumerated().compactMap { source($0.element, a, $0.offset) }
        return Answer(addon: a, sources: good, torrents: list.filter { $0["url"] == nil && $0["infoHash"] != nil }.count, failed: false)
    }

    /// Is there anything to play? nil: nobody answered.
    func has(type: String, ids: [String], wait: Double) async -> Bool? {
        let asked = addons.filter(\.on).compactMap { a in a.pick("stream", type: type, from: ids).map { (a, $0) } }
        return await withTaskGroup(of: Answer.self) { group in
            for (a, id) in asked { group.addTask { await Self.ask(a, type, id, wait: wait) } }
            var answered = false
            for await a in group {
                if !a.failed { answered = true }
                if a.sources.contains(where: { !$0.facts.fake && !$0.facts.slow && ($0.facts.lines > 0 || $0.facts.bytes != nil || $0.size != nil) }) { group.cancelAll(); return true }
            }
            return answered ? false : nil
        }
    }

    /// Every add-on is asked at once, and each answer is handed over as it comes. The order of a list is the add-on's own.
    func sources(type: String, ids: [String], each: @escaping @MainActor (Answer) -> Void) async {
        let asked = addons.filter(\.on).compactMap { a in a.pick("stream", type: type, from: ids).map { (a, $0) } }
        await withTaskGroup(of: Answer.self) { group in
            for (a, id) in asked {
                let early = ahead.removeValue(forKey: a.id + "|" + id)
                group.addTask {
                    if let early, Date().timeIntervalSince(early.at) < 600 {
                        let answer = await early.answer.value
                        if !answer.sources.isEmpty { return answer }
                    }
                    return await Self.ask(a, type, id)
                }
            }
            for await answer in group { if !Task.isCancelled { each(answer) } }
        }
    }

    nonisolated private static func source(_ o: [String: Any], _ a: Addon, _ n: Int) -> Source? {
        guard let s = o["url"] as? String, let url = URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let hints = o["behaviorHints"] as? [String: Any] ?? [:]
        let name = o["name"] as? String ?? a.name, detail = o["description"] as? String ?? o["title"] as? String ?? ""
        let file = hints["filename"] as? String
        let headers = (hints["proxyHeaders"] as? [String: Any])?["request"] as? [String: String] ?? [:]
        return Source(id: a.id + "#\(n)", addon: a.name, from: a.id, kind: a.kind, url: url, headers: headers, title: name, detail: detail, filename: file,
                      size: (hints["videoSize"] as? NSNumber)?.int64Value, hash: hints["videoHash"] as? String, group: hints["bingeGroup"] as? String,
                      subtitles: outer(o["subtitles"], a.name), facts: .init([name, detail, file ?? ""].joined(separator: " ")))
    }

    nonisolated static func outer(_ v: Any?, _ addon: String) -> [OuterSubtitle] {
        (v as? [[String: Any]] ?? []).compactMap { o in
            guard let s = o["url"] as? String, let url = URL(string: s) else { return nil }
            return OuterSubtitle(url: url, language: Language.code(o["lang"] as? String ?? o["language"] as? String ?? ""),
                                 name: o["label"] as? String ?? o["title"] as? String, addon: addon,
                                 release: [o["label"], o["title"], o["id"]].compactMap { $0 as? String }.max { $0.count < $1.count })
        }
    }

    func subtitles(type: String, ids: [String], for s: Source) async -> [OuterSubtitle] {
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-_.~")
        func pair(_ k: String, _ v: String?) -> String? { v.flatMap { $0.addingPercentEncoding(withAllowedCharacters: safe) }.map { "\(k)=\($0)" } }
        let extra = [pair("videoHash", s.hash), pair("videoSize", s.size.map(String.init)), pair("filename", s.filename)].compactMap { $0 }.joined(separator: "&")
        let asked = addons.filter(\.on).compactMap { a in a.pick("subtitles", type: type, from: ids).map { (a, $0) } }
        let found = await withTaskGroup(of: (Int, [OuterSubtitle]).self) { group in
            for (i, (a, id)) in asked.enumerated() {
                group.addTask {
                    guard let url = Self.address(a, ["subtitles", type, id] + (extra.isEmpty ? [] : [extra])) else { return (i, []) }
                    return (i, Self.outer(await Self.json(url, wait: 20)?["subtitles"], a.name))
                }
            }
            var got: [(Int, [OuterSubtitle])] = []
            for await g in group { got.append(g) }
            return got.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
        var once = Set<URL>()
        return (s.subtitles + found).filter { once.insert($0.url).inserted }
    }
}

/// The addresses of add-ons often hold a personal key, so they are kept in the phone's keychain and never leave it.
private enum Vault {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "popcorn.addons", kSecAttrAccount as String: "list"]

    static func read() -> Data? {
        var out: AnyObject?
        let q = query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func write(_ d: Data) {
        let new: [String: Any] = [kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, new as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(new) { $1 } as CFDictionary, nil)
        }
    }
}
