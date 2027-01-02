import SwiftUI

/// Films and episodes that are kept on the phone, to be watched without a network. The file comes from the owner's own add-ons, by iOS itself, so it goes
/// on also when the app is closed. Its address isn't written down anywhere: it may hold a personal key.
@MainActor
final class Downloads: NSObject, ObservableObject {
    static let shared = Downloads()

    enum State: String, Codable { case waiting, loading, ready, failed }
    struct Words: Codable { let file: String, language: String, name: String?, release: String? }
    struct Item: Codable, Identifiable {
        let id: String
        let match: MediaMatch
        var season: Int?, number: Int?, name: String?, minutes: Int?, still: URL?
        var file = ""                   // in the folder of the downloads
        var title = "", detail = "", filename: String?      // what the source said of itself
        var addon = ""
        var bytes: Int64 = 0            // as was said, and then as it is
        var lines = 0
        var dub = false
        var words: [Words] = []
        var added = Date()
        var state = State.waiting
        var trouble: String?
        var wifi = true

        var episode: Episode? { season.flatMap { s in number.map { Episode(season: s, number: $0, name: name, date: "2000-01-01", minutes: minutes, still: still) } } }
        var what: String { season.map { "עונה \($0) פרק \(number ?? 0)" } ?? (match.year ?? "") }
        var quality: String { lines >= 2160 ? "4K" : lines > 0 ? "\(lines)p" : "" }
    }
    struct Progress: Equatable { var share: Double, speed: Double, got: Int64 }
    struct Ask: Identifiable { var id: String { match.id + (episode?.id ?? "") }; let match: MediaMatch; let episode: Episode? }

    @Published private(set) var items: [Item] = []
    @Published private(set) var progress: [String: Progress] = [:]
    @Published var asks: Ask?
    /// A word for whoever asked: no room, no source.
    @Published var remark: String?

    private static let folder = URL.applicationSupportDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
    private static let list = URL.applicationSupportDirectory.appending(path: "downloads.json")
    private static func d<T>(_ k: String, _ usual: T) -> T { UserDefaults.standard.object(forKey: k) as? T ?? usual }
    static let wifiKey = "downloadWifi", limitKey = "downloadLimit", tidyKey = "downloadTidy", nextKey = "downloadNext", linesKey = "downloadLines"
    static var wifiOnly: Bool { d(wifiKey, true) }
    static var limit: Int { d(limitKey, 0) }             // in GB, 0 for none
    static var tidies: Int { d(tidyKey, 24) }            // hours after it was watched, -1 for never
    static var goesOn: Bool { d(nextKey, false) }

    private var session: URLSession!
    private var seen: [String: (at: Date, got: Int64)] = [:]
    /// iOS woke the app only for this, and waits to be told that it is done.
    var awake: (() -> Void)?

    override private init() {
        super.init()
        var at = Self.folder
        try? FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? at.setResourceValues(v)
        if let d = try? Data(contentsOf: Self.list), let l = try? JSONDecoder().decode([Item].self, from: d) { items = l }
        let c = URLSessionConfiguration.background(withIdentifier: "com.gabriel.popcorn.downloads")
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        c.httpMaximumConnectionsPerHost = 2
        c.timeoutIntervalForResource = 3 * 86400
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        Task {
            // What iOS no longer works on, though it wasn't finished, stopped for good.
            let alive = Set(await session.allTasks.compactMap { Self.name($0)?.id })
            for i in items.indices where items[i].state == .loading && !alive.contains(items[i].id) { items[i].state = .failed; items[i].trouble = "ההורדה נקטעה" }
            for i in items.indices where items[i].state == .waiting { items[i].state = .failed; items[i].trouble = "ההורדה נקטעה" }
            save()
        }
    }

    private func save() { if let d = try? JSONEncoder().encode(items) { try? d.write(to: Self.list, options: .atomic) } }
    private func at(_ id: String) -> Int? { items.firstIndex { $0.id == id } }
    static func id(_ m: MediaMatch, _ e: Episode?) -> String { m.id + "#" + Watched.part(e) }
    nonisolated private static func name(_ t: URLSessionTask) -> (id: String, ext: String)? {
        let p = (t.taskDescription ?? "").components(separatedBy: "\n")
        return p.count == 2 ? (p[0], p[1]) : nil
    }
    subscript(_ m: MediaMatch, _ e: Episode?) -> Item? { items.first { $0.id == Self.id(m, e) } }

    // MARK: to be played

    /// The file on the phone in the shape of a source.
    func source(_ m: MediaMatch, _ e: Episode?) -> Source? {
        guard let i = self[m, e], i.state == .ready else { return nil }
        let url = Self.folder.appending(path: i.file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Source(id: "local#" + i.id, addon: "מהטלפון", from: "local", kind: .other, url: url, headers: [:], title: i.title, detail: i.detail, filename: i.filename ?? i.file, size: i.bytes, hash: nil, group: nil,
                      subtitles: i.words.map { OuterSubtitle(url: Self.folder.appending(path: $0.file), language: $0.language, name: $0.name, addon: "מהטלפון", release: $0.release) },
                      facts: .init([i.title, i.detail, i.filename ?? ""].joined(separator: " ")))
    }
    /// The next episode that is here, when nobody can be asked which one it is.
    func after(_ m: MediaMatch, _ e: Episode) -> Episode? {
        items.filter { $0.match.id == m.id && $0.state == .ready }.compactMap(\.episode).filter { ($0.season, $0.number) == (e.season, e.number + 1) || ($0.season, $0.number) == (e.season + 1, 1) }.min { $0.season < $1.season }
    }

    // MARK: what there is to take

    struct Choice: Identifiable { var id: String { source.id + (dub ? "d" : "") }; let source: Source; let dub: Bool }
    struct Offer { var choices: [Choice] = []; var season: [Episode] = []; var original = "" }

    /// The best file of each quality, of a size that makes sense for it.
    func offer(_ m: MediaMatch, _ e: Episode?) async -> Offer {
        var out = Offer()
        guard let id = m.tmdb else { return out }
        let kind = m.type == "series" ? "tv" : "movie"
        guard let d = await TMDB.get("/\(kind)/\(id)?append_to_response=external_ids"), !Task.isCancelled else { return out }
        out.original = Language.plain(d["original_language"] as? String ?? "")
        let imdb = m.imdb ?? (d["external_ids"] as? [String: Any])?["imdb_id"] as? String
        let ids = [imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }, "tmdb:\(id)"].compactMap { $0 }.map { r in r + (e.map { ":\($0.season):\($0.number)" } ?? "") }
        let names = [m.title] + ["title", "name", "original_title", "original_name"].compactMap { d[$0] as? String }
        if let e { out.season = (await Episodes.load(show: id, season: e.season) ?? []).filter(\.aired) }
        let minutes = e?.minutes ?? d["runtime"] as? Int ?? (d["episode_run_time"] as? [Int])?.first ?? (e == nil ? 110 : 45)
        var all: [Source] = []
        for a in AddonStore.shared.early(type: m.type, ids: ids) { all += await a.value.sources; if Task.isCancelled { return out } }
        let good = all.filter { s in
            !s.facts.fake && !s.facts.slow && s.facts.lines > 0 && s.url.pathExtension.lowercased() != "m3u8"
                && Naming.check(s.file, names: names, year: m.year.flatMap { Int($0.prefix(4)) }, season: e?.season, episode: e?.number) != .wrong
        }
        func other(_ s: Source) -> Bool { !out.original.isEmpty && !s.facts.tongues.isEmpty && !s.facts.tongues.contains(out.original) && !s.facts.tongues.contains("*") }
        for lines in [2160, 1080, 720, 480] {
            if let s = Self.best(good.filter { $0.facts.lines == lines && !$0.facts.dub && !other($0) }, lines, max(5, minutes)) { out.choices.append(.init(source: s, dub: false)) }
        }
        let dubs = good.filter { $0.facts.dub && out.original != "he" }
        if let most = dubs.map({ min(1080, $0.facts.lines) }).max(), let s = Self.best(dubs.filter { min(1080, $0.facts.lines) == most }, most, max(5, minutes)) { out.choices.append(.init(source: s, dub: true)) }
        return out
    }
    private static func best(_ l: [Source], _ lines: Int, _ minutes: Int) -> Source? {
        let want = lines >= 2160 ? 15.0 : lines >= 1080 ? 5.5 : lines >= 720 ? 2.8 : 1.4        // megabits a second that look good on this screen
        func far(_ n: Int, _ s: Source) -> Double {
            guard let b = s.bytes, b > 0 else { return 3 + Double(n) * 0.02 }
            let r = Double(b) * 8 / 1_000_000 / Double(minutes * 60) * (s.facts.codec == "H.264" ? 0.7 : 1)
            return abs(log(r / want)) + Double(n) * 0.02 + (s.verdict == .right ? 0 : 0.2)
        }
        return l.enumerated().min { far($0.offset, $0.element) < far($1.offset, $1.element) }?.element
    }

    // MARK: taking

    static var free: Int64 { (try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0 }
    var used: Int64 { items.filter { $0.state == .ready }.reduce(0) { $0 + $1.bytes } }
    private var coming: Int64 { items.filter { $0.state == .loading }.reduce(0) { $0 + max(0, $1.bytes - (progress[$1.id]?.got ?? 0)) } }

    /// Why there is no room for it, or nil. What was watched already makes room by itself, if that is allowed.
    private func room(_ need: Int64) -> String? {
        func short() -> String? {
            if Self.free - coming - need < 2_000_000_000 { return "אין מספיק מקום פנוי בטלפון" }
            if Self.limit > 0, used + coming + need > Int64(Self.limit) * 1_000_000_000 { return "ההורדות הגיעו למגבלה של \(Self.limit)GB" }
            return nil
        }
        while let s = short() {
            guard Self.tidies >= 0, let old = watched.min(by: { ($0.1) < ($1.1) })?.0 else { return s }
            remove(old.id)
        }
        return nil
    }

    func take(_ m: MediaMatch, _ e: Episode?, _ s: Source) {
        let id = Self.id(m, e)
        if let s = room(s.bytes ?? 1_500_000_000) { remark = s; return }
        if let i = at(id) { guard items[i].state == .failed || items[i].state == .waiting else { return }; items.remove(at: i) }
        var i = Item(id: id, match: m, season: e?.season, number: e?.number, name: e?.name, minutes: e?.minutes, still: e?.still)
        i.title = s.title; i.detail = s.detail; i.filename = s.filename; i.addon = s.addon; i.bytes = s.bytes ?? 0; i.lines = s.facts.lines; i.dub = s.facts.dub
        i.state = .loading
        i.wifi = Self.wifiOnly
        items.append(i)
        save()
        var r = URLRequest(url: s.url)
        r.allowsCellularAccess = !Self.wifiOnly
        for (k, v) in s.headers { r.setValue(v, forHTTPHeaderField: k) }
        let t = session.downloadTask(with: r), said = ((s.filename ?? s.url.lastPathComponent) as NSString).pathExtension.lowercased()
        t.taskDescription = id + "\n" + (["mkv", "mp4", "m4v", "mov", "avi", "ts", "webm"].contains(said) ? said : "mkv")
        if let b = s.bytes { t.countOfBytesClientExpectsToReceive = b }
        t.resume()
        Haptics.saved()
        Task { await words(m, e, s, id) }
    }
    /// The words that go with it, in Hebrew and in English.
    private func words(_ m: MediaMatch, _ e: Episode?, _ s: Source, _ id: String) async {
        guard let n = m.tmdb else { return }
        let imdb: String? = if let i = m.imdb { i } else { (await TMDB.get("/\(m.type == "series" ? "tv" : "movie")/\(n)/external_ids"))?["imdb_id"] as? String }
        let ids = [imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }, "tmdb:\(n)"].compactMap { $0 }.map { r in r + (e.map { ":\($0.season):\($0.number)" } ?? "") }
        let all = await AddonStore.shared.subtitles(type: m.type, ids: ids, for: s), mine = Prefs.language.isEmpty ? "he" : Prefs.language
        func fit(_ l: String) -> [OuterSubtitle] { all.filter { $0.language == l }.map { ($0, WordsFit.alike($0.release, s.filename ?? s.title)) }.sorted { $0.1 > $1.1 }.map(\.0) }
        var kept: [Words] = []
        for w in Array(fit(mine).prefix(5)) + Array(fit("en").prefix(mine == "en" ? 0 : 2)) {
            guard let (d, r) = try? await URLSession.shared.data(from: w.url), (200..<300).contains((r as? HTTPURLResponse)?.statusCode ?? 200), d.count > 200, d.count < 12_000_000 else { continue }
            let f = UUID().uuidString + ".sub"
            guard (try? d.write(to: Self.folder.appending(path: f))) != nil else { continue }
            kept.append(.init(file: f, language: w.language, name: w.name, release: w.release))
        }
        guard let i = at(id) else { for k in kept { try? FileManager.default.removeItem(at: Self.folder.appending(path: k.file)) }; return }
        items[i].words = kept
        save()
    }

    /// The other episodes of the season, each in the quality and by the maker of the first.
    func season(_ m: MediaMatch, _ list: [Episode], like s: Source) {
        for e in list where self[m, e] == nil { items.append(.init(id: Self.id(m, e), match: m, season: e.season, number: e.number, name: e.name, minutes: e.minutes, still: e.still, lines: s.facts.lines, dub: s.facts.dub)) }
        save()
        Task {
            for e in list where self[m, e]?.state == .waiting {
                let c = await alike(m, e, lines: s.facts.lines, dub: s.facts.dub, group: s.group)
                guard let i = at(Self.id(m, e)) else { continue }               // taken off the list meanwhile
                if let c { take(m, e, c) } else { items[i].state = .failed; items[i].trouble = "לא נמצא מקור"; save() }
                if remark != nil, let i = at(Self.id(m, e)), items[i].state == .waiting { items.removeAll { $0.state == .waiting && $0.match.id == m.id }; save(); break }
            }
        }
    }
    private func alike(_ m: MediaMatch, _ e: Episode?, lines: Int, dub: Bool, group: String?) async -> Source? {
        let o = await offer(m, e), same = o.choices.filter { $0.dub == dub }
        return same.first { $0.source.group != nil && $0.source.group == group }?.source ?? same.min { abs($0.source.facts.lines - lines) < abs($1.source.facts.lines - lines) }?.source
    }
    func again(_ i: Item) {
        guard let n = at(i.id) else { return }
        items[n].state = .waiting; items[n].trouble = nil
        Task {
            if let s = await alike(i.match, i.episode, lines: i.lines > 0 ? i.lines : 1080, dub: i.dub, group: nil) { take(i.match, i.episode, s) }
            else if let n = at(i.id) { items[n].state = .failed; items[n].trouble = "לא נמצא מקור"; save() }
        }
    }

    // MARK: leaving

    func remove(_ id: String) {
        guard let n = at(id) else { return }
        let i = items.remove(at: n)
        progress[id] = nil; seen[id] = nil
        for f in [i.file] + i.words.map(\.file) where !f.isEmpty { try? FileManager.default.removeItem(at: Self.folder.appending(path: f)) }
        session.getAllTasks { l in for t in l where Self.name(t)?.id == id { t.cancel() } }
        save()
    }
    func removeAll() { for i in items { remove(i.id) } }

    /// What is here and was watched to its end, with the day it was.
    var watched: [(Item, Date)] {
        items.filter { $0.state == .ready }.compactMap { i in
            guard let s = Watched.shared.entries[i.match.id]?.spots[Watched.part(i.episode)], s.share >= Watched.Entry.enough, s.date > i.added else { return nil }
            return (i, s.date)
        }
    }
    /// Called when a film was closed, and when the app is opened.
    func tidy() {
        guard PlayerCenter.shared.request == nil else { return }
        let done = watched
        if Self.goesOn { for (i, _) in done { follow(i) } }
        guard Self.tidies >= 0 else { return }
        for (i, d) in done where Date().timeIntervalSince(d) > Double(Self.tidies) * 3600 { remove(i.id) }
    }
    private var followed = Set<String>()
    /// The next episode takes the place of the one that was watched.
    private func follow(_ i: Item) {
        guard let e = i.episode, let show = i.match.tmdb, followed.insert(i.id).inserted, !NetState.shared.mobile || !Self.wifiOnly else { return }
        Task {
            var n = await Episodes.load(show: show, season: e.season)?.first { $0.number == e.number + 1 }
            if n == nil { n = await Episodes.load(show: show, season: e.season + 1)?.first }
            guard let n, n.aired, self[i.match, n] == nil, !GoOn.finished(i.match, n), let s = await alike(i.match, n, lines: i.lines, dub: i.dub, group: nil) else { return }
            take(i.match, n, s)
            remark = nil
        }
    }
}

extension Downloads: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten got: Int64, totalBytesExpectedToWrite all: Int64) {
        guard let n = Self.name(t) else { return }
        Task { @MainActor in
            let now = Date(), was = seen[n.id]
            if let was, now.timeIntervalSince(was.at) < 1 { return }
            seen[n.id] = (now, got)
            guard let i = at(n.id) else { return t.cancel() }
            if all > 0, items[i].bytes != all { items[i].bytes = all }
            let speed = was.map { Double(got - $0.got) / now.timeIntervalSince($0.at) } ?? 0, old = progress[n.id]?.speed ?? speed
            progress[n.id] = .init(share: items[i].bytes > 0 ? min(1, Double(got) / Double(items[i].bytes)) : 0, speed: old == 0 ? speed : old * 0.7 + speed * 0.3, got: got)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo at: URL) {
        guard let n = Self.name(t) else { return }
        // The file is gone as soon as this returns, so it is moved right here.
        let code = (t.response as? HTTPURLResponse)?.statusCode ?? 200, size = Int64((try? at.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let name = UUID().uuidString + "." + n.ext, to = URL.applicationSupportDirectory.appending(path: "Downloads").appending(path: name)
        let fine = (200..<300).contains(code) && size > 15_000_000
        let moved = fine && (try? FileManager.default.moveItem(at: at, to: to)) != nil
        Task { @MainActor in
            guard let i = self.at(n.id) else { if moved { try? FileManager.default.removeItem(at: to) }; return }
            progress[n.id] = nil; seen[n.id] = nil
            if moved {
                items[i].file = name; items[i].bytes = size; items[i].state = .ready; items[i].trouble = nil; items[i].added = Date()
            } else {
                items[i].state = .failed
                items[i].trouble = !fine ? ((200..<300).contains(code) ? "המקור עוד לא מוכן להורדה" : "השרת לא נתן את הקובץ") : "אין מספיק מקום פנוי בטלפון"
            }
            save()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        guard let e, let n = Self.name(t), (e as? URLError)?.code != .cancelled else { return }
        let rest = (e as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in
            guard let i = at(n.id), items[i].state == .loading else { return }
            // Cut in the middle, it goes on from there, a few times.
            let times = cuts[n.id] ?? 0
            if let rest, times < 4 {
                cuts[n.id] = times + 1
                let again = self.session.downloadTask(withResumeData: rest)
                again.taskDescription = t.taskDescription
                return again.resume()
            }
            progress[n.id] = nil
            items[i].state = .failed
            items[i].trouble = (e as? URLError)?.code == .notConnectedToInternet ? "אין אינטרנט" : "ההורדה נקטעה"
            save()
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in awake?(); awake = nil }
    }
}
@MainActor private var cuts: [String: Int] = [:]

// MARK: - the key

/// Takes a title to the phone, shows how far it is, and that it is here.
struct DownloadKey: View {
    let match: MediaMatch
    var episode: Episode?
    var size: CGFloat = 44
    var glass = false
    @ObservedObject private var store = Downloads.shared
    @State private var sure = false

    var body: some View {
        let i = store[match, episode]
        Button {
            Haptics.tick()
            if i == nil { store.asks = .init(match: match, episode: episode) } else if i?.state == .failed, let i { store.again(i) } else { sure = true }
        } label: {
            if glass { mark(i).frame(width: size, height: size).glassKey(Circle()) } else { mark(i).frame(width: size, height: size).contentShape(Rectangle()) }
        }
        .buttonStyle(.plain)
        .confirmationDialog(i?.state == .ready ? "הפרק שמור בטלפון" : "ההורדה עוד לא הסתיימה", isPresented: $sure, titleVisibility: .hidden) {
            if let i { Button(i.state == .ready ? "מחיקה מהטלפון" : "ביטול ההורדה", role: .destructive) { withAnimation { store.remove(i.id) } } }
            Button("חזרה", role: .cancel) {}
        }
        .accessibilityLabel(i == nil ? "הורדה לטלפון" : i?.state == .ready ? "שמור בטלפון" : i?.state == .failed ? "ההורדה נכשלה, לנסות שוב" : "בהורדה")
    }

    @ViewBuilder private func mark(_ i: Downloads.Item?) -> some View { DownloadMark(item: i, size: size) }
}

struct DownloadMark: View {
    let item: Downloads.Item?
    let size: CGFloat
    @ObservedObject private var store = Downloads.shared
    var body: some View {
        switch item?.state {
        case nil: Image(systemName: "arrow.down.to.line").font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
        case .ready: Image(systemName: "checkmark.circle.fill").font(.system(size: size * 0.46, weight: .medium)).foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.arrow.circlepath").font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.orange)
        case .waiting, .loading:
            let p = item.flatMap { store.progress[$0.id] }?.share ?? 0
            ZStack {
                Circle().stroke(.white.opacity(0.22), lineWidth: 2.5)
                Circle().trim(from: 0, to: max(0.03, p)).stroke(.white, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: size * 0.16, height: size * 0.16)
            }
            .frame(width: size * 0.5, height: size * 0.5)
            .environment(\.layoutDirection, .leftToRight)
            .animation(.linear(duration: 0.8), value: p)
        }
    }
}

// MARK: - how good

struct DownloadSheet: View {
    let ask: Downloads.Ask
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = Downloads.shared
    @State private var episode: Episode?
    @State private var offer: Downloads.Offer?
    @State private var whole = false

    private var left: [Episode] { (offer?.season ?? []).filter { store[ask.match, $0] == nil } }

    var body: some View {
        NavigationStack {
            SettingsForm {
                Section {
                    HStack(spacing: 13) {
                        Poster(url: ask.match.poster, points: 52).frame(width: 52, height: 78).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ask.match.title).font(.system(size: 18, weight: .bold)).lineLimit(2)
                            if let e = episode { Text(e.label).font(.system(size: 14)).foregroundStyle(SettingsLook.quiet) }
                            Text("פנוי בטלפון: \(Self.size(Downloads.free))").font(.system(size: 13)).foregroundStyle(SettingsLook.quiet)
                        }
                    }
                    .padding(.vertical, 4)
                    if left.count > 1, episode != nil {
                        Picker("מה להוריד", selection: $whole) { Text("רק הפרק הזה").tag(false); Text("העונה (\(left.count))").tag(true) }.pickerStyle(.segmented)
                    }
                }
                Section {
                    if let offer {
                        if offer.choices.isEmpty { Text("אין כרגע קובץ שאפשר להוריד").foregroundStyle(SettingsLook.quiet) }
                        ForEach(offer.choices) { c in row(c) }
                    } else {
                        HStack(spacing: 12) { ProgressView(); Text("מחפש קבצים בתוספים…").foregroundStyle(SettingsLook.quiet) }
                    }
                } header: { Text("איכות") } footer: {
                    Text((whole ? "שאר הפרקים יורדים באותה איכות. הגודל הוא של פרק אחד. " : "") + (Downloads.wifiOnly ? "ההורדה רק ב-Wi-Fi, וממשיכה גם כשהאפליקציה סגורה." : "ההורדה ממשיכה גם כשהאפליקציה סגורה."))
                }
            }
            .navigationTitle("הורדה לטלפון")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("ביטול") { dismiss() } } }
        }
        .tint(.white)
        .presentationDetents([.medium, .large])
        .presentationBackground(SettingsLook.ground)
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
        .task {
            episode = ask.episode
            if ask.match.type == "series", episode == nil {
                episode = await GoOn.episode(ask.match)
                if episode == nil, let id = ask.match.tmdb { episode = await Episodes.load(show: id, season: 1)?.first }
            }
            let o = await store.offer(ask.match, episode)
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { offer = o } }
        }
    }

    static func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    private func row(_ c: Downloads.Choice) -> some View {
        Button {
            UserDefaults.standard.set(c.source.facts.lines, forKey: Downloads.linesKey)
            let rest = whole ? left.filter { $0.id != episode?.id } : []
            store.take(ask.match, episode, c.source)
            if store.remark == nil, !rest.isEmpty { store.season(ask.match, rest, like: c.source) }
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.dub ? "מדובב לעברית" : c.source.facts.lines == 2160 ? "4K" : c.source.facts.lines == 1080 ? "1080p, מומלץ לטלפון" : "\(c.source.facts.lines)p").font(.system(size: 16.5, weight: .semibold))
                    let more = [c.dub ? c.source.facts.quality : nil, c.source.facts.hdr, c.source.facts.sound, c.source.addon].compactMap { $0 }.joined(separator: " · ")
                    Text(more).font(.system(size: 13)).foregroundStyle(SettingsLook.quiet).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(c.source.sizeText ?? "").font(.system(size: 15, weight: .medium)).foregroundStyle(SettingsLook.quiet)
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 22)).foregroundStyle(.white)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - the page

/// What is on the phone, how much room it takes, and how it is kept in order.
struct DownloadsPage: View {
    @ObservedObject private var store = Downloads.shared
    @AppStorage(Downloads.wifiKey) private var wifi = true
    @AppStorage(Downloads.limitKey) private var limit = 0
    @AppStorage(Downloads.tidyKey) private var tidy = 24
    @AppStorage(Downloads.nextKey) private var next = false
    @State private var all = false

    private var shows: [(match: MediaMatch, list: [Downloads.Item])] {
        Dictionary(grouping: store.items, by: \.match.id).values.map { l in (l[0].match, l.sorted { ($0.season ?? 0, $0.number ?? 0) < ($1.season ?? 0, $1.number ?? 0) }) }
            .sorted { ($0.list.map(\.added).max() ?? .distantPast) > ($1.list.map(\.added).max() ?? .distantPast) }
    }

    var body: some View {
        let seen = store.watched.map(\.0), gain = seen.reduce(0) { $0 + $1.bytes }
        SettingsForm {
            Section { room }
            if !seen.isEmpty {
                Section {
                    Button { withAnimation { for i in seen { store.remove(i.id) } }; Haptics.saved() } label: {
                        Label("לפנות \(DownloadSheet.size(gain)) ממה שכבר ראית", systemImage: "wand.and.sparkles").font(.system(size: 16.5, weight: .semibold)).foregroundStyle(.white)
                    }
                } footer: { Text(seen.count == 1 ? "הורדה אחת שנצפתה עד הסוף." : "\(seen.count) הורדות שנצפו עד הסוף.") }
            }
            if store.items.isEmpty {
                Section { Text("עוד אין הורדות. בעמוד של סרט או פרק לוחצים על החץ למטה.").font(.system(size: 15)).foregroundStyle(SettingsLook.quiet).padding(.vertical, 6) }
            }
            ForEach(shows, id: \.match.id) { s in
                Section(s.match.title) {
                    ForEach(s.list) { i in row(i) }
                        .onDelete { at in for n in at { store.remove(s.list[n].id) } }
                }
            }
            Section {
                Toggle("הורדה רק ב-Wi-Fi", isOn: $wifi)
                Picker("מקום מרבי להורדות", selection: $limit) { Text("ללא הגבלה").tag(0); ForEach([5, 10, 20, 50, 100], id: \.self) { Text("\($0)GB").tag($0) } }
                Picker("מחיקה אחרי צפייה", selection: $tidy) { Text("מיד").tag(0); Text("אחרי יום").tag(24); Text("אחרי שבוע").tag(168); Text("לא למחוק").tag(-1) }
                Toggle("הפרק הבא יורד לבד", isOn: $next)
            } header: { Text("ניהול חכם") } footer: {
                Text(tidy < 0 ? "כשאין מקום, הורדה חדשה לא תתחיל." : "כשאין מקום להורדה חדשה, מה שכבר ראית נמחק קודם. מה שעוד לא ראית לא נמחק אף פעם לבד.")
            }
            if store.items.count > 1 {
                Section { Button("מחיקת כל ההורדות", role: .destructive) { all = true } }
            }
        }
        .navigationTitle("הורדות ואחסון")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("למחוק את כל ההורדות מהטלפון?", isPresented: $all, titleVisibility: .visible) {
            Button("מחיקת הכול", role: .destructive) { withAnimation { store.removeAll() } }
            Button("ביטול", role: .cancel) {}
        }
    }

    private var room: some View {
        let free = max(0, Downloads.free), whole = max(free + store.used, Int64((try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity ?? 1)), other = max(0, whole - free - store.used)
        return VStack(alignment: .leading, spacing: 12) {
            GeometryReader { g in
                let w = g.size.width - 4
                HStack(spacing: 2) {
                    Rectangle().fill(Color(red: 1, green: 0.776, blue: 0.294)).frame(width: max(store.used > 0 ? 4 : 0, w * Double(store.used) / Double(whole)))
                    Rectangle().fill(.white.opacity(0.35)).frame(width: max(0, w * Double(other) / Double(whole)))
                    Rectangle().fill(.white.opacity(0.1))
                }
            }
            .frame(height: 12)
            .clipShape(Capsule())
            HStack(spacing: 16) {
                dot(Color(red: 1, green: 0.776, blue: 0.294), "הורדות", store.used)
                dot(.white.opacity(0.35), "שאר הטלפון", other)
                dot(.white.opacity(0.14), "פנוי", free)
            }
        }
        .padding(.vertical, 8)
    }
    private func dot(_ c: Color, _ name: String, _ b: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(c).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12.5)).foregroundStyle(SettingsLook.quiet)
                Text(DownloadSheet.size(b)).font(.system(size: 14, weight: .semibold))
            }
        }
    }

    private func row(_ i: Downloads.Item) -> some View {
        HStack(spacing: 12) {
            Button { if i.state == .ready { PlayerCenter.shared.settings = false; Task { try? await Task.sleep(nanoseconds: 500_000_000); PlayerCenter.shared.play(i.match, episode: i.episode) } } } label: {
                HStack(spacing: 12) {
                    Color(white: 0.16).frame(width: 92, height: 52)
                        .overlay { Poster(url: i.still ?? Backdrops.shared.url(i.match.id) ?? i.match.poster, points: 92) }
                        .overlay { if i.state == .ready { Image(systemName: "play.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).frame(width: 26, height: 26).background(Circle().fill(.black.opacity(0.55))) } }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(i.season == nil ? i.match.title : [i.what, i.name].compactMap { $0 }.joined(separator: ": ")).font(.system(size: 15, weight: .medium)).lineLimit(2)
                        Text(status(i)).font(.system(size: 12.5)).foregroundStyle(i.state == .failed ? .orange : SettingsLook.quiet).lineLimit(1).monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            DownloadKey(match: i.match, episode: i.episode, size: 40)
        }
        .padding(.vertical, 3)
    }
    private func status(_ i: Downloads.Item) -> String {
        switch i.state {
        case .ready:
            let left = GoOn.finished(i.match, i.episode) ? "נצפה" : GoOn.left(i.match, i.episode)
            return [i.quality, DownloadSheet.size(i.bytes), left].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .waiting: return "ממתין לתורו"
        case .failed: return (i.trouble ?? "ההורדה נקטעה") + ", לחיצה מנסה שוב"
        case .loading:
            guard let p = store.progress[i.id] else { return i.wifi && NetState.shared.mobile ? "מחכה ל-Wi-Fi" : "מתחיל…" }
            return "\(Int(p.share * 100))% · \(DownloadSheet.size(p.got)) מתוך \(DownloadSheet.size(i.bytes))" + (p.speed > 50_000 ? " · \(DownloadSheet.size(Int64(p.speed)))/ש׳" : "")
        }
    }
}

/// On the first page: what can be watched also without a network.
struct DownloadShelf: View {
    @ObservedObject private var store = Downloads.shared
    @State private var page = false

    var body: some View {
        let ready = store.items.filter { $0.state == .ready }.sorted { $0.added > $1.added }, rest = store.items.filter { $0.state == .loading || $0.state == .waiting }
        if !ready.isEmpty || !rest.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Button { Haptics.tick(); page = true } label: {
                    HStack(spacing: 7) {
                        Text("ההורדות שלי").font(.title3.bold())
                        Image(systemName: "chevron.forward").font(.system(size: 13, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                    }
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) { ForEach((rest + ready).prefix(20)) { card($0) } }.padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
                .frame(height: Pad.size(101) + 46)
            }
            .sheet(isPresented: $page) {
                NavigationStack {
                    DownloadsPage().toolbar { ToolbarItem(placement: .confirmationAction) { Button("סיום") { page = false } } }
                }
                .tint(.white)
                .presentationBackground(SettingsLook.ground)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
            }
        }
    }

    private func card(_ i: Downloads.Item) -> some View {
        Button { if i.state == .ready { PlayerCenter.shared.play(i.match, episode: i.episode) } else { Haptics.tick(); page = true } } label: {
            VStack(alignment: .leading, spacing: 7) {
                Color(white: 0.13).frame(width: Pad.size(180), height: Pad.size(101))
                    .overlay { Poster(url: i.still ?? Backdrops.shared.url(i.match.id) ?? i.match.poster, points: Pad.size(180)) }
                    .overlay { if i.state != .ready { Color.black.opacity(0.45); DownloadMark(item: i, size: 56) } }
                    .overlay { if let e = i.episode { EpisodeProgress(match: i.match, episode: e) } }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(i.match.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                    Text(i.what).font(.caption).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
                .frame(width: Pad.size(180), alignment: .leading)
            }
        }
        .buttonStyle(TileStyle())
        .contextMenu { Button(role: .destructive) { withAnimation { store.remove(i.id) } } label: { Label("מחיקה מהטלפון", systemImage: "trash") } }
    }
}
