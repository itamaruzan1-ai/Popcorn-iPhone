import CryptoKit
import Network
import Security
import SwiftUI

/// Popcorn on the TV, talked to directly in the home's own network. They get to know each other once, by a code that the TV shows; from then
/// on everything between them is locked with a key that only the two have. (The other half is Link.kt in the TV's app.)
@MainActor
final class TVLink: ObservableObject {
    static let shared = TVLink()

    enum Trouble: LocalizedError {
        case silent, code, closed, stranger, addons, other(String)
        var errorDescription: String? {
            switch self {
            case .silent: return "אין תשובה מהטלוויזיה. צריך שפופקורן יהיה פתוח בסטרימר, באותה רשת Wi‑Fi."
            case .code: return "הקוד לא נכון. כדאי לבדוק שוב מה כתוב בטלוויזיה."
            case .closed: return "בטלוויזיה צריך לפתוח הגדרות ← חיבור לאייפון, כדי שיופיע קוד."
            case .stranger: return "הטלוויזיה לא מכירה את האייפון הזה. צריך לחבר מחדש."
            case .addons: return "בטלוויזיה עוד אין תוספים."
            case .other(let s): return s
            }
        }
    }
    struct Now: Equatable {
        let match: MediaMatch
        let episode: Episode?
        let at: Double
        let paused: Bool
    }

    @Published private(set) var name = UserDefaults.standard.string(forKey: "tv.name")
    @Published private(set) var found: [String] = []
    @Published private(set) var now: Now?               // what plays on the TV
    var paired: Bool { name != nil && PairKey.read() != nil }
    private var browser: NWBrowser?
    private var synced: Double { get { UserDefaults.standard.double(forKey: "tv.synced") } set { UserDefaults.standard.set(newValue, forKey: "tv.synced") } }
    private var sent: Date { get { UserDefaults.standard.object(forKey: "tv.sent") as? Date ?? .distantPast } set { UserDefaults.standard.set(newValue, forKey: "tv.sent") } }

    // MARK: finding

    func look(_ on: Bool) {
        browser?.cancel()
        browser = nil
        guard on else { return }
        let b = NWBrowser(for: .bonjour(type: "_popcorn._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { r -> String? in if case .service(let n, _, _, _) = r.endpoint { return n }; return nil }.sorted()
            Task { @MainActor in self?.found = names }
        }
        b.start(queue: .main)
        browser = b
    }

    // MARK: asking

    private enum Lock { case code(String), key(SymmetricKey) }

    private func ask(_ question: [String: Any], _ lock: Lock, at tv: String, wait: Double) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: question)
        let answer = try await Wire.talk(to: .service(name: tv, type: "_popcorn._tcp", domain: "local.", interface: nil), wait: wait) { hello in
            guard let h = try? JSONSerialization.jsonObject(with: hello) as? [String: Any], h["app"] as? String == "popcorn",
                  let hi = (h["hi"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw Trouble.silent }
            let key: SymmetricKey, head: Data
            switch lock {
            case .key(let k): key = k; head = Data("t".utf8)
            case .code(let code):
                guard let pub = (h["pub"] as? String).flatMap({ Data(base64Encoded: $0) }), !pub.isEmpty else { throw Trouble.closed }
                let mine = P256.KeyAgreement.PrivateKey(), theirs = try P256.KeyAgreement.PublicKey(derRepresentation: pub)
                let shared = try mine.sharedSecretFromKeyAgreement(with: theirs).withUnsafeBytes { Data($0) }
                key = SymmetricKey(data: SHA256.hash(data: shared + Data("popcorn\(code)".utf8)))
                let der = mine.publicKey.derRepresentation
                head = Data("p".utf8) + Data([UInt8(der.count >> 8), UInt8(der.count & 255)]) + der
            }
            guard let sealed = try AES.GCM.seal(body, using: key, authenticating: hi + Data([1])).combined else { throw Trouble.silent }
            return (head + sealed, { a in
                if let box = try? AES.GCM.SealedBox(combined: a), let open = try? AES.GCM.open(box, using: key, authenticating: hi + Data([2])) { return open }
                return a                // an unlocked word: why it refused
            })
        }
        guard let j = try JSONSerialization.jsonObject(with: answer) as? [String: Any] else { throw Trouble.silent }
        if let e = j["error"] as? String {
            throw ["code": Trouble.code, "closed": .closed, "stranger": .stranger, "addons": .addons][e] ?? .other("הטלוויזיה לא הצליחה (\(e))")
        }
        return j
    }

    /// The name may have changed since (two streamers, another number after it), so whatever answers and knows the key is the one.
    private func ask(_ op: String, _ more: [String: Any] = [:], wait: Double = 6) async throws -> [String: Any] {
        guard let name, let key = PairKey.read() else { throw Trouble.stranger }
        return try await ask(more.merging(["op": op]) { a, _ in a }, .key(SymmetricKey(data: key)), at: name, wait: wait)
    }

    // MARK: the first meeting

    func pair(_ tv: String, code: String) async throws -> Int {
        let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        var q = settings
        q["token"] = key.base64EncodedString()
        q["phone"] = UIDevice.current.name
        let a = try await ask(q, .code(code), at: tv, wait: 60)
        PairKey.write(key)
        name = tv
        UserDefaults.standard.set(tv, forKey: "tv.name")
        synced = 0
        sent = .distantPast
        Task { await sync() }
        return a["addons"] as? Int ?? 0
    }
    func forget() {
        PairKey.write(nil)
        name = nil
        now = nil
        UserDefaults.standard.removeObject(forKey: "tv.name")
    }

    /// The add-ons and the choices that hold on the TV too.
    private var settings: [String: Any] {
        let d = UserDefaults.standard
        var prefs: [String: Any] = ["subtitleLanguage": Prefs.language, "autoNext": Prefs.next, "originalSound": Prefs.original, "autoSync": Prefs.sync, "smartSources": Prefs.smart,
                                    "preferImax": Prefs.imax, "mostLines": Prefs.most, "jump": Int(Prefs.jump), "smartWait": Int(Prefs.patience)]
        for il in [true, false] { for tv in [true, false] { prefs[Prefs.leadKey(israeli: il, tv: tv)] = Prefs.lead(israeli: il, tv: tv).rawValue } }
        for (k, v) in d.dictionary(forKey: "sourceRules") as? [String: String] ?? [:] { prefs["rule.\(k)"] = v }
        return ["prefs": prefs, "addons": AddonStore.shared.addons.map { a in
            ["address": a.address.absoluteString, "name": a.name, "manifest": a.manifest ?? "", "on": a.on, "role": a.role?.rawValue ?? "",
             "resources": a.resources.map { ["name": $0.name, "types": $0.types, "prefixes": $0.prefixes] }] as [String: Any]
        }]
    }
    /// After something was changed here.
    func tell() async -> Int? { paired ? (try? await ask("addons", settings, wait: 60))?["addons"] as? Int : nil }

    // MARK: playing

    /// The very source that plays here goes with it, so the TV looks for nothing.
    func play(_ m: MediaMatch, episode: Episode?, at: Double?, source: Source? = nil, words: OuterSubtitle? = nil, delay: Double = 0) async throws {
        var q: [String: Any] = ["t": Self.json(m)]
        if let e = episode {
            q["s"] = e.season
            q["e"] = e.number
            if let n = e.name { q["name"] = n }
            if let n = e.minutes { q["minutes"] = n }
        }
        if let at { q["at"] = at }
        if let s = source {
            q["source"] = ["url": s.url.absoluteString, "headers": s.headers, "name": s.title, "detail": s.detail, "file": s.filename ?? "", "size": s.size ?? 0, "hash": s.hash ?? "",
                           "group": s.group ?? "", "from": s.from, "addon": s.addon,
                           "subtitles": s.subtitles.map { ["url": $0.url.absoluteString, "lang": $0.language, "label": $0.name ?? ""] }] as [String: Any]
        }
        if let w = words { q["words"] = ["url": w.url.absoluteString, "lang": w.language, "name": w.name ?? "", "addon": w.addon, "delay": delay] as [String: Any] }
        _ = try await ask("play", q, wait: 4)
        now = Now(match: m, episode: episode, at: at ?? 0, paused: false)
    }

    /// The film goes on here, from the same moment, and stops there.
    func take() async throws {
        let a = try await ask("take", wait: 8)
        now = nil
        guard let m = Self.match(a["t"]) else { throw Trouble.other("בטלוויזיה כבר לא מתנגן כלום") }
        let e = Self.episode(a), at = a["at"] as? Double ?? 0
        var source: Source?
        if let s = a["source"] as? [String: Any] { source = Source.sent(s) }
        PlayerCenter.shared.go(PlayRequest(match: m, episode: e, at: at, source: source))
    }

    // MARK: what was watched

    private var busy = false
    /// Both sides tell each other what was watched since the last time.
    func sync() async {
        guard paired, !busy, !NetState.shared.mobile else { return }
        busy = true
        defer { busy = false }
        let start = Date()
        let mine = Watched.shared.since(sent).map { m, part, s -> [String: Any] in
            let p = part.split(separator: ":").compactMap { Int($0) }
            return ["t": Self.json(m), "s": p.count == 2 ? p[0] : 0, "e": p.count == 2 ? p[1] : 0, "at": s.at, "l": s.length, "d": Int64(s.date.timeIntervalSince1970 * 1000)]
        }
        guard let a = try? await ask("sync", ["since": Int64(synced), "spots": mine], wait: 5) else { now = nil; return }
        sent = start
        for o in a["spots"] as? [[String: Any]] ?? [] {
            guard let m = Self.match(o["t"]), let at = o["at"] as? Double, let l = o["l"] as? Double, let d = o["d"] as? Double else { continue }
            Watched.shared.merge(m, Self.episode(o), .init(at: at, length: l, date: Date(timeIntervalSince1970: d / 1000)))
        }
        Watched.shared.save()
        synced = a["time"] as? Double ?? synced
        if let n = a["now"] as? [String: Any], let m = Self.match(n["t"]) {
            now = Now(match: m, episode: Self.episode(n), at: n["at"] as? Double ?? 0, paused: n["paused"] as? Bool ?? false)
        } else { now = nil }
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
    typealias Reply = (Data, @Sendable (Data) throws -> Data)

    static func talk(to end: NWEndpoint, wait: Double, _ answer: @escaping @Sendable (Data) throws -> Reply) async throws -> Data {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(min(wait, 8))
        tcp.noDelay = true
        let c = NWConnection(to: end, using: NWParameters(tls: nil, tcp: tcp))
        defer { c.cancel() }
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await ready(c)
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
    @State private var chosen: String?
    @State private var code = ""
    @State private var busy = false
    @State private var said: String?
    @State private var good = false
    @FocusState private var typing: Bool

    private var target: String? { chosen ?? (link.found.count == 1 ? link.found[0] : nil) }

    var body: some View {
        Form {
            if let name = link.name, link.paired {
                Section {
                    LabeledContent("מחובר", value: name.replacingOccurrences(of: "Popcorn ", with: ""))
                    Button("לשלוח שוב את התוספים וההגדרות") { send() }.disabled(busy)
                    Button("ניתוק", role: .destructive) { link.forget(); said = nil }
                } footer: {
                    Text("\"הפעלה בטלוויזיה\" פותחת עכשיו את הסרט ישר בפופקורן שבסטרימר, מאותה דקה. מה שנצפה שם מופיע גם כאן.")
                }
            } else {
                Section {
                    if link.found.isEmpty { HStack(spacing: 10) { ProgressView(); Text("מחפש את פופקורן בטלוויזיה…").foregroundStyle(.secondary) } }
                    ForEach(link.found, id: \.self) { n in
                        Button { chosen = n; typing = true } label: {
                            HStack { Text(n.replacingOccurrences(of: "Popcorn ", with: "")).foregroundStyle(.white); Spacer(); if n == target { Image(systemName: "checkmark") } }
                        }
                    }
                } header: { Text("טלוויזיות ברשת") } footer: {
                    Text("בסטרימר: פופקורן ← הגדרות ← חיבור לאייפון. שם יופיע קוד. שני המכשירים צריכים להיות באותה רשת Wi‑Fi.")
                }
                if target != nil {
                    Section("הקוד שבטלוויזיה") {
                        TextField("000000", text: $code)
                            .keyboardType(.numberPad)
                            .focused($typing)
                            .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                            .multilineTextAlignment(.center)
                            .environment(\.layoutDirection, .leftToRight)
                            .onChange(of: code) { _, c in
                                let d = String(c.filter(\.isNumber).prefix(6))
                                if d != c { code = d } else if d.count == 6 { pair() }
                            }
                    }
                }
            }
            if busy { HStack(spacing: 10) { ProgressView(); Text("מחבר…").foregroundStyle(.secondary) } }
            if let said { Text(said).font(.callout).foregroundStyle(good ? Color.green : Color.red) }
        }
        .navigationTitle("הטלוויזיה")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { link.look(true) }
        .onDisappear { link.look(false) }
    }

    private func pair() {
        guard !busy, let target else { return }
        busy = true
        said = nil
        typing = false
        Task {
            do {
                let n = try await link.pair(target, code: code)
                good = true
                said = n == 0 ? "מחובר. כשיהיו כאן תוספים, אפשר לשלוח אותם לטלוויזיה מהעמוד הזה." : n == 1 ? "מחובר, והתוסף עבר לטלוויזיה" : "מחובר, ו-\(n) תוספים עברו לטלוויזיה"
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

/// A line above the page while something plays on the TV: one tap, and it goes on here.
struct TVNowBar: View {
    @ObservedObject private var link = TVLink.shared
    @State private var hidden: String?
    @State private var busy = false

    var body: some View {
        if let n = link.now, hidden != key(n) {
            HStack(spacing: 12) {
                Image(systemName: "tv").font(.system(size: 17, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text("מתנגן בטלוויזיה").font(.caption2).foregroundStyle(.white.opacity(0.65))
                    Text([n.match.title, n.episode?.label].compactMap { $0 }.joined(separator: " · ")).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(action: take) {
                    if busy { ProgressView().tint(.black).frame(width: 70) } else { Text("להמשיך כאן").font(.footnote.weight(.bold)) }
                }
                .foregroundStyle(.black).padding(.horizontal, 12).frame(height: 32).background(Capsule().fill(.white)).disabled(busy)
                Button { withAnimation { hidden = key(n) } } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 28, height: 32) }.foregroundStyle(.white.opacity(0.7))
                    .accessibilityLabel("הסתרה")
            }
            .foregroundStyle(.white)
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(white: 0.15)))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.7))
            .padding(.horizontal, 14)
            .frame(maxWidth: 560)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    private func key(_ n: TVLink.Now) -> String { n.match.id + (n.episode?.id ?? "") }
    private func take() {
        busy = true
        Task {
            do { try await TVLink.shared.take() } catch { await TVLink.shared.sync() }
            busy = false
        }
    }
}
