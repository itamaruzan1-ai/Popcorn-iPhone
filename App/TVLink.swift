import CryptoKit
import Network
import Security
import SwiftUI

/// A Popcorn in this home: on the TV, on an iPad or on an iPhone.
struct Device: Identifiable, Hashable {
    enum Kind { case tv, pad, phone }
    let id: String                      // its name in the network: "Popcorn iPad 3F7A"
    var kind: Kind { id.hasPrefix("Popcorn iPad") ? .pad : id.hasPrefix("Popcorn iPhone") ? .phone : .tv }
    var title: String { switch kind { case .tv: return "הטלוויזיה"; case .pad: return "אייפד"; case .phone: return "אייפון" } }
    var icon: String { switch kind { case .tv: return "tv"; case .pad: return "ipad"; case .phone: return "iphone" } }
    /// Tells two of a kind apart.
    var detail: String { kind == .tv ? id.replacingOccurrences(of: "Popcorn ", with: "") : String(id.suffix(4)) }

    @MainActor static let mine: Device = {
        let d = UserDefaults.standard
        let tag = d.string(forKey: "device.tag") ?? { let s = String(format: "%04X", Int.random(in: 0...0xFFFF)); d.set(s, forKey: "device.tag"); return s }()
        return Device(id: "Popcorn \(Pad.on ? "iPad" : "iPhone") \(tag)")
    }()
}

/// The Popcorns of this home talk to each other directly, inside its own network. A new one is let in by a code that one of them shows; from
/// then on everything between them is locked with one key that only they have. (The TV's half is Link.kt in its own app.)
@MainActor
final class TVLink: ObservableObject {
    static let shared = TVLink()

    enum Trouble: LocalizedError {
        case silent, code, closed, stranger, addons, other(String)
        var errorDescription: String? {
            switch self {
            case .silent: return "אין תשובה. צריך שפופקורן יהיה פתוח גם שם, באותה רשת Wi‑Fi."
            case .code: return "הקוד לא נכון. כדאי לבדוק שוב מה כתוב במכשיר השני."
            case .closed: return "במכשיר השני צריך להציג קוד: הגדרות ← חיבור."
            case .stranger: return "המכשירים עוד לא מכירים. מחברים פעם אחת בהגדרות ← המכשירים שלי."
            case .addons: return "בטלוויזיה עוד אין תוספים."
            case .other(let s): return s
            }
        }
    }
    struct Now: Equatable {
        let device: Device
        let match: MediaMatch
        let episode: Episode?
        let at: Double
        let paused: Bool
    }

    @Published private(set) var name = UserDefaults.standard.string(forKey: "tv.name")      // of the TV
    @Published private(set) var found: [Device] = []
    @Published private(set) var now: Now?               // what plays on another one
    @Published private(set) var code: String?           // shown here for a new device
    @Published private(set) var joined = 0              // grows when one was let in
    private var wrong = 0
    private var linked: Bool { PairKey.read() != nil }
    var paired: Bool { name != nil && linked }
    /// Where a film can go: the TV also when it sleeps, the others only while Popcorn is open there.
    var others: [Device] { guard linked else { return [] }; return (name.map { [Device(id: $0)] } ?? []) + found.filter { $0.id != name } }

    private var browser: NWBrowser?
    private var listener: NWListener?
    private var active = false, page = false

    // MARK: being there

    /// While the app is on the screen, and the owner has another device or is connecting one.
    func present(_ on: Bool) { active = on; settle() }
    func look(_ on: Bool) { page = on; if !on { code = nil }; settle() }
    private func settle() {
        let on = active && (linked || page)
        if on == (browser != nil) { return }
        guard on else {
            browser?.cancel(); listener?.cancel()
            browser = nil; listener = nil
            found = []
            return
        }
        let b = NWBrowser(for: .bonjour(type: "_popcorn._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let names = Set(results.compactMap { r -> String? in if case .service(let n, _, _, _) = r.endpoint { return n }; return nil })
            Task { @MainActor in
                guard let self, self.browser != nil else { return }
                self.found = names.filter { $0 != Device.mine.id }.sorted().map { Device(id: $0) }
            }
        }
        b.start(queue: .main)
        browser = b
        guard let l = try? NWListener(using: .tcp) else { return }
        l.service = .init(name: Device.mine.id, type: "_popcorn._tcp")
        l.newConnectionHandler = { c in Task { @MainActor in await TVLink.shared.serve(c) } }
        l.stateUpdateHandler = { _ in }
        l.start(queue: DispatchQueue(label: "popcorn.door"))
        listener = l
    }

    func showCode() { wrong = 0; code = String(format: "%06d", Int.random(in: 0...999_999)) }
    func hideCode() { code = nil }

    // MARK: asking

    private enum Lock { case code(String), key(SymmetricKey) }
    nonisolated private static func meeting(_ mine: P256.KeyAgreement.PrivateKey, _ theirs: Data, _ code: String) throws -> SymmetricKey {
        let shared = try mine.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(derRepresentation: theirs)).withUnsafeBytes { Data($0) }
        return SymmetricKey(data: SHA256.hash(data: shared + Data("popcorn\(code)".utf8)))
    }
    nonisolated private static func seal(_ d: Data, _ k: SymmetricKey, _ about: Data) throws -> Data {
        guard let s = try AES.GCM.seal(d, using: k, authenticating: about).combined else { throw Trouble.silent }
        return s
    }
    nonisolated private static func open(_ d: Data, _ k: SymmetricKey, _ about: Data) -> Data? {
        (try? AES.GCM.SealedBox(combined: d)).flatMap { try? AES.GCM.open($0, using: k, authenticating: about) }
    }

    private func ask(_ question: [String: Any], _ lock: Lock, at device: String, wait: Double) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: question)
        let answer = try await Wire.talk(to: device, wait: wait) { hello in
            guard let h = try? JSONSerialization.jsonObject(with: hello) as? [String: Any], h["app"] as? String == "popcorn",
                  let hi = (h["hi"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw Trouble.silent }
            let key: SymmetricKey, head: Data
            switch lock {
            case .key(let k): key = k; head = Data("t".utf8)
            case .code(let code):
                guard let pub = (h["pub"] as? String).flatMap({ Data(base64Encoded: $0) }), !pub.isEmpty else { throw Trouble.closed }
                let mine = P256.KeyAgreement.PrivateKey(), der = mine.publicKey.derRepresentation
                key = try TVLink.meeting(mine, pub, code)
                head = Data("p".utf8) + Data([UInt8(der.count >> 8), UInt8(der.count & 255)]) + der
            }
            // What isn't locked is only a word: why it refused.
            return (head + (try TVLink.seal(body, key, hi + Data([1]))), { a in TVLink.open(a, key, hi + Data([2])) ?? a })
        }
        guard let j = try JSONSerialization.jsonObject(with: answer) as? [String: Any] else { throw Trouble.silent }
        if let e = j["error"] as? String {
            throw ["code": Trouble.code, "closed": .closed, "stranger": .stranger, "addons": .addons, "nothing": .other("שם כבר לא מתנגן כלום")][e] ?? .other("המכשיר השני לא הצליח (\(e))")
        }
        return j
    }

    private func ask(_ op: String, _ more: [String: Any] = [:], of device: Device, wait: Double = 6) async throws -> [String: Any] {
        guard let key = PairKey.read() else { throw Trouble.stranger }
        return try await ask(more.merging(["op": op]) { a, _ in a }, .key(SymmetricKey(data: key)), at: device.id, wait: wait)
    }

    // MARK: answering

    private func serve(_ c: NWConnection) async {
        let hi = Data((0..<16).map { _ in UInt8.random(in: 0...255) }), code = self.code
        let mine = code.map { _ in P256.KeyAgreement.PrivateKey() }
        let hello: [String: Any] = ["app": "popcorn", "v": 1, "name": Device.mine.id, "hi": hi.base64EncodedString(), "pub": mine?.publicKey.derRepresentation.base64EncodedString() ?? ""]
        guard let h = try? JSONSerialization.data(withJSONObject: hello) else { return c.cancel() }
        await Wire.serve(c, hello: h) { m in
            func no(_ why: String) -> Data { Data("{\"error\":\"\(why)\"}".utf8) }
            let m = Data(m)
            guard m.count > 30 else { return no("unknown") }
            let first = m[0] == UInt8(ascii: "p"), key: SymmetricKey, from: Int
            if first {
                guard let mine, let code else { return no("closed") }
                let n = Int(m[1]) << 8 | Int(m[2])
                guard m.count > 3 + n, let k = try? TVLink.meeting(mine, Data(m[3..<(3 + n)]), code) else { return no("code") }
                key = k
                from = 3 + n
            } else {
                guard let k = PairKey.read() else { return no("stranger") }
                key = SymmetricKey(data: k)
                from = 1
            }
            guard let d = TVLink.open(Data(m[from...]), key, hi + Data([1])) else {
                if first { await TVLink.shared.missed() }
                return no(first ? "code" : "stranger")
            }
            let a = await TVLink.shared.answer(d, first)
            return (try? TVLink.seal(a, key, hi + Data([2]))) ?? no("unknown")
        }
    }
    /// A code can't be guessed: after a few tries there is another one.
    private func missed() { wrong += 1; if wrong >= 5, code != nil { showCode() } }

    private func answer(_ d: Data, _ first: Bool) async -> Data {
        let q = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        let a = first ? await meet(q) : reply(q)
        return (try? JSONSerialization.data(withJSONObject: a)) ?? Data("{\"error\":\"unknown\"}".utf8)
    }

    private func reply(_ q: [String: Any]) -> [String: Any] {
        switch q["op"] as? String {
        case "sync":
            Self.learn(q["spots"])
            let since = Date(timeIntervalSince1970: (q["since"] as? Double ?? 0) / 1000), lists = Self.lists(Date(timeIntervalSince1970: (q["lists"] as? Double ?? 0) / 1000))
            Self.learn(votes: q["votes"], stars: q["stars"])
            return ["ok": true, "time": Int64(Date().timeIntervalSince1970 * 1000), "spots": Self.told(since), "votes": lists.votes, "stars": lists.stars, "now": PlayerCenter.shared.model.flatMap { Self.json($0, whole: false) } ?? NSNull()]
        case "take":
            guard let m = PlayerCenter.shared.model, var j = Self.json(m, whole: true) else { return ["error": "nothing"] }
            j["ok"] = true
            m.closing = true
            return j
        case "play":
            guard active else { return ["error": "closed"] }
            guard let m = Self.match(q["t"]) else { return ["error": "unknown"] }
            PlayerCenter.shared.go(PlayRequest(match: m, episode: Self.episode(q), at: q["at"] as? Double, source: (q["source"] as? [String: Any]).flatMap(Source.sent)))
            return ["ok": true]
        case "addons": return ["ok": true, "addons": AddonStore.shared.addons.count]      // each phone has its own order and choices
        default: return ["error": "unknown"]
        }
    }

    // MARK: the first meeting

    /// One key for the whole home: whoever already has one keeps it, and the new one takes it. So an iPad that met this phone knows the TV too.
    func pair(_ device: Device, code: String) async throws -> Int {
        let key = PairKey.read() ?? Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        var q = settings
        q["token"] = key.base64EncodedString()
        q["phone"] = Pad.on ? "האייפד" : "האייפון"
        if let name, device.kind != .tv { q["tv"] = name }
        if device.kind == .tv, let k = Gemini.forTV { q["gemini"] = k }
        if device.kind == .tv, let f = OwnFont.data { q["font"] = f.base64EncodedString() }
        let a = try await ask(q, .code(code), at: device.id, wait: 60)
        PairKey.write((a["token"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { $0.count == 32 ? $0 : nil } ?? key)
        if device.kind == .tv { know(device.id) } else if name == nil, let tv = a["tv"] as? String { know(tv) }
        let list = a["list"] as? [[String: Any]] ?? []
        if AddonStore.shared.addons.isEmpty { await AddonStore.shared.take(list) }
        forgetTimes()
        settle()
        Task { await sync() }
        return device.kind == .tv ? a["addons"] as? Int ?? 0 : AddonStore.shared.addons.count
    }
    private func know(_ tv: String) { name = tv; UserDefaults.standard.set(tv, forKey: "tv.name") }

    private func meet(_ q: [String: Any]) async -> [String: Any] {
        guard let given = (q["token"] as? String).flatMap({ Data(base64Encoded: $0) }), given.count == 32 else { return ["error": "token"] }
        let key = PairKey.read() ?? given
        PairKey.write(key)
        if name == nil, let tv = q["tv"] as? String { know(tv) }
        var a: [String: Any] = ["ok": true, "token": key.base64EncodedString(), "list": settings["addons"] ?? []]
        if let name { a["tv"] = name }
        // A new iPad gets the add-ons and the choices of the phone.
        if AddonStore.shared.addons.isEmpty {
            await AddonStore.shared.take(q["addons"] as? [[String: Any]] ?? [])
            for (k, v) in q["prefs"] as? [String: Any] ?? [:] where !k.hasPrefix("rule.") && k != "mostLines" { UserDefaults.standard.set(v, forKey: k) }
        }
        a["addons"] = AddonStore.shared.addons.count
        code = nil
        joined += 1
        forgetTimes()
        return a
    }
    func forget() {
        PairKey.write(nil)
        name = nil
        now = nil
        UserDefaults.standard.removeObject(forKey: "tv.name")
        forgetTimes()
        settle()
    }

    /// The add-ons and the choices that hold on the TV too.
    private var settings: [String: Any] {
        let d = UserDefaults.standard
        var prefs: [String: Any] = ["subtitleLanguage": Prefs.language, "autoNext": Prefs.next, "originalSound": Prefs.original, "autoSync": Prefs.sync, "autoTranslate": Prefs.translates, "smartSources": Prefs.smart,
                                    "preferImax": Prefs.imax, "mostLines": Prefs.most, "jump": Int(Prefs.jump), "smartWait": Int(Prefs.patience)]
        for il in [true, false] { for tv in [true, false] { prefs[Prefs.leadKey(israeli: il, tv: tv)] = Prefs.lead(israeli: il, tv: tv).rawValue } }
        for (k, v) in d.dictionary(forKey: "sourceRules") as? [String: String] ?? [:] { prefs["rule.\(k)"] = v }
        return ["prefs": prefs, "addons": AddonStore.shared.addons.map { a in
            ["address": a.address.absoluteString, "name": a.name, "manifest": a.manifest ?? "", "on": a.on, "role": a.role?.rawValue ?? "",
             "resources": a.resources.map { ["name": $0.name, "types": $0.types, "prefixes": $0.prefixes] }] as [String: Any]
        }]
    }
    /// After something was changed here. Only the TV follows; another phone has its own choices.
    func tell() async -> Int? {
        let d = UserDefaults.standard
        guard paired, let name, !AddonStore.shared.addons.isEmpty else { return nil }
        var q = settings
        if let k = Gemini.forTV { q["gemini"] = k }
        // Empty when it was taken out.
        let font = d.bool(forKey: "font.untold")
        if font { q["font"] = OwnFont.data?.base64EncodedString() ?? "" }
        guard let a = try? await ask("addons", q, of: Device(id: name), wait: 60) else { return nil }
        // An older Popcorn on the TV doesn't know it, and hears it again after it was updated.
        if q["gemini"] != nil, a["gemini"] != nil { d.set(true, forKey: "gemini.told"); d.set(false, forKey: "gemini.forgot") }
        if font, a["font"] != nil { d.set(false, forKey: "font.untold") }
        return a["addons"] as? Int
    }

    /// A wish for one title was changed on its page. The TV hears it now, or when it is on again.
    func wishes() {
        UserDefaults.standard.set(true, forKey: "tv.untold")
        telling?.cancel()
        telling = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)       // several come together
            if !Task.isCancelled { await catchUp() }
        }
    }
    private var telling: Task<Void, Never>?
    private var keyTried = false            // once each time the app is opened
    private func catchUp() async {
        let d = UserDefaults.standard
        let key = Gemini.shared.on && !d.bool(forKey: "gemini.told") && !keyTried
        let font = d.bool(forKey: "font.untold") && !keyTried       // an older Popcorn on the TV doesn't know it yet
        guard d.bool(forKey: "tv.untold") || key || font else { return }
        keyTried = true
        d.set(false, forKey: "tv.untold")
        if await tell() == nil { d.set(true, forKey: "tv.untold") }
    }

    // MARK: playing

    /// The very source that plays here goes with it, so the other one looks for nothing.
    func play(_ m: MediaMatch, episode: Episode?, at: Double?, source: Source? = nil, words: OuterSubtitle? = nil, delay: Double = 0, on device: Device? = nil) async throws {
        guard let to = device ?? name.map({ Device(id: $0) }) else { throw Trouble.stranger }
        var q: [String: Any] = ["t": Self.json(m)]
        if let e = episode {
            q["s"] = e.season
            q["e"] = e.number
            if let n = e.name { q["name"] = n }
            if let n = e.minutes { q["minutes"] = n }
        }
        if let at { q["at"] = at }
        if let s = source { q["source"] = Self.json(s) }
        // What was translated here isn't a file that can be fetched there.
        if let w = words, w.url.scheme != PlayerModel.made { q["words"] = ["url": w.url.absoluteString, "lang": w.language, "name": w.name ?? "", "addon": w.addon, "delay": delay] as [String: Any] }
        _ = try await ask("play", q, of: to, wait: 4)
        now = Now(device: to, match: m, episode: episode, at: at ?? 0, paused: false)
        if to.kind == .tv { TVIsland.shared.begin(m, episode, at: at ?? 0); TVPlay.shared.sent(m, episode) }
    }

    /// The film goes on here, from the same moment, and stops there.
    /// What the TV plays this moment, for the small remote.
    struct Playing { let match: MediaMatch, episode: Episode?, at: Double, length: Double, paused: Bool, on: Bool, more: Bool, light: Int?, hue: Int? }
    enum Answer { case on(Playing), nothing, silent }
    /// A key of the small remote; an empty one only asks.
    func act(_ what: String, island: Bool = false) async -> Answer {
        guard let name else { return .nothing }
        do {
            var q: [String: Any] = ["act": what]
            if island, let n = HomeNumber.mine { q["island"] = n }
            let a = try await ask("do", q, of: Device(id: name), wait: 5)
            guard let n = a["now"] as? [String: Any], let m = Self.match(n["t"]) else { return .nothing }
            return .on(Playing(match: m, episode: Self.episode(n), at: n["at"] as? Double ?? 0, length: n["l"] as? Double ?? 0, paused: n["paused"] as? Bool ?? false,
                               on: n["on"] as? Bool ?? true, more: n["more"] as? Bool ?? false, light: n["light"] as? Int, hue: n["hue"] as? Int))
        } catch Trouble.other(_) { return .nothing } catch { return .silent }
    }

    /// It ended there.
    func gone() { if now != nil { now = nil } }

    func take() async throws {
        guard let there = now?.device else { return }
        let a = try await ask("take", of: there, wait: 8)
        if there.kind == .tv { TVIsland.shared.end() }
        now = nil
        guard let m = Self.match(a["t"]) else { throw Trouble.other("שם כבר לא מתנגן כלום") }
        PlayerCenter.shared.go(PlayRequest(match: m, episode: Self.episode(a), at: a["at"] as? Double ?? 0, source: (a["source"] as? [String: Any]).flatMap(Source.sent)))
    }

    // MARK: what was watched

    private var busy = false
    private func time(_ k: String, _ d: Device) -> Double { (UserDefaults.standard.dictionary(forKey: "device.times")?["\(k).\(d.id)"] as? Double) ?? 0 }
    private func time(_ k: String, _ d: Device, _ v: Double) {
        var all = UserDefaults.standard.dictionary(forKey: "device.times") ?? [:]
        all["\(k).\(d.id)"] = v
        UserDefaults.standard.set(all, forKey: "device.times")
    }
    private func forgetTimes() { UserDefaults.standard.removeObject(forKey: "device.times") }

    /// Each tells the others what was watched since the last time.
    func sync() async {
        guard linked, !busy, !NetState.shared.mobile else { return }
        busy = true
        defer { busy = false }
        var playing: Now?
        for d in others {
            let start = Date().timeIntervalSince1970
            let lists = Self.lists(Date(timeIntervalSince1970: time("told", d)))
            guard let a = try? await ask("sync", ["since": Int64(time("synced", d)), "spots": Self.told(Date(timeIntervalSince1970: time("sent", d))),
                                                  "lists": Int64(time("heard", d)), "votes": lists.votes, "stars": lists.stars], of: d, wait: 4) else { continue }
            // An older version there doesn't know the lists yet, and hears them all when it does.
            if a["votes"] != nil {
                time("told", d, start)
                Self.learn(votes: a["votes"], stars: a["stars"])
                time("heard", d, a["time"] as? Double ?? 0)
            }
            time("sent", d, start)
            Self.learn(a["spots"])
            time("synced", d, a["time"] as? Double ?? 0)
            if playing == nil, let n = a["now"] as? [String: Any], let m = Self.match(n["t"]) {
                playing = Now(device: d, match: m, episode: Self.episode(n), at: n["at"] as? Double ?? 0, paused: n["paused"] as? Bool ?? false)
            }
        }
        if now != playing { now = playing }
        if let p = playing, p.device.kind == .tv { TVIsland.shared.notice(p.match, p.episode, at: p.at) }
        if let name, others.contains(where: { $0.id == name }) { await catchUp() }
    }
    private static func told(_ since: Date) -> [[String: Any]] {
        Watched.shared.since(since).map { m, part, s in
            let p = part.split(separator: ":").compactMap { Int($0) }
            return ["t": json(m), "s": p.count == 2 ? p[0] : 0, "e": p.count == 2 ? p[1] : 0, "at": s.at, "l": s.length, "d": Int64(s.date.timeIntervalSince1970 * 1000)]
        }
    }
    private static func learn(_ spots: Any?) {
        let l = spots as? [[String: Any]] ?? []
        guard !l.isEmpty else { return }
        for o in l {
            guard let m = match(o["t"]), let at = o["at"] as? Double, let l = o["l"] as? Double, let d = o["d"] as? Double else { continue }
            Watched.shared.merge(m, episode(o), .init(at: at, length: l, date: Date(timeIntervalSince1970: d / 1000)))
        }
        Watched.shared.save()
    }

    /// The own list, what was liked and what wasn't, and the favorites, with the time of every change.
    private static func lists(_ since: Date) -> (votes: [[String: Any]], stars: [[String: Any]]) {
        func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }
        return (Taste.shared.since(since).filter { $0.match.tmdb != nil }.map { ["t": json($0.match), "v": $0.vote?.rawValue ?? "", "d": ms($0.date)] },
                Favorites.shared.since(since).filter { $0.match.tmdb != nil }.map { ["t": json($0.match), "on": $0.on, "d": ms($0.date)] })
    }
    private static func learn(votes: Any?, stars: Any?) {
        func date(_ o: [String: Any]) -> Date? { (o["d"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } }
        Taste.shared.merge((votes as? [[String: Any]] ?? []).compactMap { o in
            guard let m = match(o["t"]), let d = date(o) else { return nil }
            let v = o["v"] as? String ?? ""
            guard v.isEmpty || Taste.Vote(rawValue: v) != nil else { return nil }
            return (match: m, vote: Taste.Vote(rawValue: v), date: d)
        })
        for o in stars as? [[String: Any]] ?? [] {
            if let m = match(o["t"]), let d = date(o), let on = o["on"] as? Bool { Favorites.shared.merge(m, on: on, date: d) }
        }
    }

    private static func json(_ s: Source) -> [String: Any] {
        ["url": s.url.absoluteString, "headers": s.headers, "name": s.title, "detail": s.detail, "file": s.filename ?? "", "size": s.size ?? 0, "hash": s.hash ?? "",
         "group": s.group ?? "", "from": s.from, "addon": s.addon, "subtitles": s.subtitles.map { ["url": $0.url.absoluteString, "lang": $0.language, "label": $0.name ?? ""] }]
    }
    private static func json(_ p: PlayerModel, whole: Bool) -> [String: Any]? {
        guard p.stage == .on else { return nil }
        var j: [String: Any] = ["t": json(p.match), "s": p.episode?.season ?? 0, "e": p.episode?.number ?? 0, "name": p.episode?.name ?? "", "at": p.clock.time, "l": p.length, "paused": p.paused]
        if let m = p.mix { j["at"] = p.clock.time + m.later }          // elsewhere the dubbed file itself plays
        if whole, let s = p.mix?.voice ?? p.source, !s.isLocal { j["source"] = json(s) }
        return j
    }

    private static func json(_ m: MediaMatch) -> [String: Any] {
        ["id": m.tmdb ?? 0, "k": m.type, "n": m.title, "y": m.year.flatMap { Int($0.prefix(4)) } ?? 0, "p": m.poster.map { "/" + $0.lastPathComponent } ?? "", "o": m.overview ?? ""]
    }
    private static func match(_ o: Any?) -> MediaMatch? {
        guard let t = o as? [String: Any], let id = t["id"] as? Int, id > 0, let n = t["n"] as? String, let k = t["k"] as? String else { return nil }
        let y = t["y"] as? Int ?? 0, p = t["p"] as? String ?? ""
        return MediaMatch(title: n, year: y > 0 ? String(y) : nil, type: k, tmdb: id, imdb: nil, poster: p.hasPrefix("/") ? URL(string: "https://image.tmdb.org/t/p/w342\(p)") : URL(string: p), overview: t["o"] as? String)
    }
    private static func episode(_ o: [String: Any]) -> Episode? {
        guard let s = o["s"] as? Int, let e = o["e"] as? Int, e > 0 else { return nil }
        return Episode(season: s, number: e, name: (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// One question and its answer, every message with its length before it.
private enum Wire {
    /// The other side of `talk`: says hello, hears one question, and answers it.
    static func serve(_ c: NWConnection, hello: Data, _ answer: @escaping @Sendable (Data) async -> Data) async {
        defer { c.cancel() }
        let late = Task { try await Task.sleep(nanoseconds: 60_000_000_000); c.cancel() }
        defer { late.cancel() }
        do {
            try await ready(c)
            try await write(c, hello)
            try await write(c, await answer(try await read(c)))
            try await Task.sleep(nanoseconds: 300_000_000)          // the last bytes leave before the line is cut
        } catch {}
    }

    typealias Reply = (Data, @Sendable (Data) throws -> Data)

    /// Where a device was found. Looking for its name again before every question takes long on a weak Wi-Fi.
    private static let book = Book()
    private actor Book {
        private var known: [String: NWEndpoint] = [:]
        subscript(_ n: String) -> NWEndpoint? { known[n] }
        func put(_ n: String, _ e: NWEndpoint?) { known[n] = e }
    }
    static func talk(to name: String, wait: Double, _ answer: @escaping @Sendable (Data) throws -> Reply) async throws -> Data {
        let start = Date()
        if let there = await book[name] {
            // The device may have another address by now, or none: then it is looked for by its name.
            do { return try await talk(to: there, wait: min(wait, 4), learn: nil, answer) } catch TVLink.Trouble.silent {
                await book.put(name, nil)
                guard Date().timeIntervalSince(start) < 3.5 || wait > 5 else { throw TVLink.Trouble.silent }
            }
        }
        return try await talk(to: .service(name: name, type: "_popcorn._tcp", domain: "local.", interface: nil), wait: wait, learn: name, answer)
    }

    private static func talk(to end: NWEndpoint, wait: Double, learn: String?, _ answer: @escaping @Sendable (Data) throws -> Reply) async throws -> Data {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(min(wait, 8))
        tcp.noDelay = true
        let c = NWConnection(to: end, using: NWParameters(tls: nil, tcp: tcp))
        defer { c.cancel() }
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await ready(c)
                if let learn, let at = c.currentPath?.remoteEndpoint, case .hostPort = at { await book.put(learn, at) }
                let (m, open) = try answer(try await read(c))
                try await write(c, m)
                return try open(try await read(c))
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                c.cancel()              // whoever waits for it is told at once
                throw TVLink.Trouble.silent
            }
            defer { group.cancelAll() }
            guard let d = try await group.next() else { throw TVLink.Trouble.silent }
            return d
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    private static func ready(_ c: NWConnection) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            c.stateUpdateHandler = { s in
                switch s {
                case .ready: if once.first() { k.resume() }
                case .failed, .cancelled: if once.first() { k.resume(throwing: TVLink.Trouble.silent) }
                default: break
                }
            }
            c.start(queue: DispatchQueue(label: "popcorn.tv"))
        }
    }
    private static func bytes(_ c: NWConnection, _ n: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Data, Error>) in
            c.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, _, _ in
                if let d, d.count == n { k.resume(returning: d) } else { k.resume(throwing: TVLink.Trouble.silent) }
            }
        }
    }
    private static func read(_ c: NWConnection) async throws -> Data {
        let n = try await bytes(c, 4).reduce(0) { $0 << 8 | Int($1) }
        guard n > 0, n < 4_000_000 else { throw TVLink.Trouble.silent }
        return try await bytes(c, n)
    }
    private static func write(_ c: NWConnection, _ d: Data) async throws {
        let head = Data([UInt8(d.count >> 24 & 255), UInt8(d.count >> 16 & 255), UInt8(d.count >> 8 & 255), UInt8(d.count & 255)])
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            c.send(content: head + d, completion: .contentProcessed { e in if e == nil { k.resume() } else { k.resume(throwing: TVLink.Trouble.silent) } })
        }
    }
}

/// The key that only this phone and the TV have.
private enum PairKey {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "popcorn.tv", kSecAttrAccount as String: "key"]
    static func read() -> Data? {
        var out: AnyObject?
        return SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    static func write(_ d: Data?) {
        SecItemDelete(query as CFDictionary)
        guard let d else { return }
        SecItemAdd(query.merging([kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
}

// MARK: - the page in the settings

struct TVPage: View {
    @ObservedObject private var link = TVLink.shared
    @State private var chosen: Device?
    @State private var code = ""
    @State private var busy = false
    @State private var said: String?
    @State private var good = false
    @FocusState private var typing: Bool

    var body: some View {
        SettingsForm {
            if !link.others.isEmpty {
                Section {
                    ForEach(link.others) { d in LabeledContent { Text(d.detail) } label: { Label(d.title, systemImage: d.icon) } }
                    if link.paired { Button("לשלוח שוב לטלוויזיה את התוספים") { send() }.disabled(busy) }
                } header: { Text("המכשירים שלי") } footer: {
                    Text("בנגן, הכפתור של AirPlay מעביר את הסרט לכל אחד מהם, מאותה דקה. מה שנצפה באחד מופיע גם בשאר.")
                }
            }
            Section {
                if link.found.isEmpty { HStack(spacing: 10) { ProgressView(); Text("מחפש מכשירים…").foregroundStyle(.secondary) } }
                ForEach(link.found) { d in
                    Button { chosen = d; code = ""; said = nil; typing = true } label: {
                        HStack { Label("\(d.title) · \(d.detail)", systemImage: d.icon).foregroundStyle(.white); Spacer(); if d == chosen { Image(systemName: "checkmark") } }
                    }
                }
                if let chosen {
                    TextField("הקוד שמופיע ב\(chosen.kind == .tv ? "טלוויזיה" : chosen.title)", text: $code)
                        .keyboardType(.numberPad)
                        .focused($typing)
                        .font(.system(size: code.isEmpty ? 17 : 32, weight: .bold, design: .rounded).monospacedDigit())
                        .multilineTextAlignment(.center)
                        .onChange(of: code) { _, c in
                            let d = String(c.filter(\.isNumber).prefix(6))
                            if d != c { code = d } else if d.count == 6 { pair() }
                        }
                }
            } header: { Text("חיבור למכשיר אחר") } footer: {
                Text("בטלוויזיה: פופקורן ← הגדרות ← חיבור לאייפון. באייפד או באייפון: באותו עמוד כמו כאן, \"הצגת קוד\". צריך אותה רשת Wi‑Fi.")
            }
            Section {
                if let c = link.code {
                    Text(c.prefix(3) + " " + c.suffix(3)).font(.system(size: 44, weight: .heavy, design: .rounded).monospacedDigit()).frame(maxWidth: .infinity).environment(\.layoutDirection, .leftToRight)
                        .accessibilityLabel(c.map(String.init).joined(separator: " "))
                } else { Button("הצגת קוד") { link.showCode() } }
            } header: { Text("לחבר מכשיר אחר אל זה") } footer: {
                Text("מקלידים את הקוד במכשיר השני. מכשיר חדש מקבל לבד גם את התוספים וההגדרות, וגם את הטלוויזיה.")
            }
            if busy { HStack(spacing: 10) { ProgressView(); Text("מחבר…").foregroundStyle(.secondary) } }
            if let said { Text(said).font(.callout).foregroundStyle(good ? Color.green : Color.red) }
            if !link.others.isEmpty { Section { Button("ניתוק מכל המכשירים", role: .destructive) { link.forget(); said = nil } } }
        }
        .navigationTitle("המכשירים שלי")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { link.look(true) }
        .onDisappear { link.look(false) }
        .onChange(of: link.joined) { _, _ in good = true; said = "מחובר"; Buzz.shared.play(.success) }
    }

    private func pair() {
        guard !busy, let chosen else { return }
        busy = true
        said = nil
        typing = false
        Task {
            do {
                let n = try await link.pair(chosen, code: code)
                good = true
                said = n == 0 ? "מחובר" : n == 1 ? "מחובר, עם תוסף אחד" : "מחובר, עם \(n) תוספים"
                self.chosen = nil
                Haptics.strong()
            } catch { good = false; said = error.localizedDescription }
            code = ""
            busy = false
        }
    }
    private func send() {
        busy = true
        Task {
            let n = await link.tell()
            good = n != nil
            said = n == nil ? TVLink.Trouble.silent.errorDescription : "נשלח"
            busy = false
        }
    }
}

// MARK: - "it plays on the TV"

/// A line above the page while something plays on another device: one tap, and it goes on here.
