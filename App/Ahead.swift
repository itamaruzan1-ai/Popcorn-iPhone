import BackgroundTasks
import SwiftUI
import UserNotifications

/// What is coming for the owner: the next episodes of the series that are watched or saved, and the day a saved film reaches home.
/// The notifications are set ahead for those days, so they come also when the app stays closed.
@MainActor
final class Ahead: ObservableObject {
    static let shared = Ahead()
    nonisolated static let task = "com.gabriel.popcorn.look"
    static let seriesKey = "alerts.series", filmsKey = "alerts.films"

    struct Item: Codable, Identifiable {
        var id: String { match.id + (day ?? "") }
        let match: MediaMatch
        var day: String?            // when it can be watched here
        var what: String            // "עונה 2 פרק 4"
        var name: String?
    }
    private struct Kept: Codable {
        var items: [Item] = []
        var waiting: [String: String] = [:]         // saved films that aren't at home yet, and the day they should be
        var date = Date.distantPast
        var asked = ""                              // for which titles
    }

    @Published private(set) var items: [Item] = []
    private var kept = Kept()
    private var busy = false
    private let file = URL.applicationSupportDirectory.appending(path: "ahead.json")

    init() {
        if let d = try? Data(contentsOf: file), let k = try? JSONDecoder().decode(Kept.self, from: d) { kept = k; items = k.items }
    }

    private static func on(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    private var series: [MediaMatch] {
        let since = Date().addingTimeInterval(-120 * 86400), taste = Taste.shared
        let seen = Watched.shared.entries.values.filter { $0.match.type == "series" && $0.last > since && ($0.finished > 0 || $0.minutes >= 12) && taste.vote(for: $0.match) != .disliked }
            .sorted { $0.last > $1.last }.map(\.match)
        var once = Set<String>()
        return Array((seen + taste.wantList.filter { $0.type == "series" }).filter { $0.tmdb != nil && once.insert($0.id).inserted }.prefix(40))
    }
    private var films: [MediaMatch] { Array(Taste.shared.wantList.filter { $0.type == "movie" && $0.tmdb != nil && Watched.shared.entries[$0.id]?.finished ?? 0 == 0 }.prefix(60)) }

    // MARK: looking

    func refresh(quiet: Bool = false) async {
        let series = series, films = films, asked = (series + films).map(\.id).sorted().joined(separator: ",")
        guard !busy, asked != kept.asked || Date().timeIntervalSince(kept.date) > 8 * 3600 else { return }
        busy = true
        defer { busy = false }
        var out: [Item] = [], arrived: [MediaMatch] = [], waiting: [String: String] = [:], silent = 0
        let today = Self.day(Date())
        for start in stride(from: 0, to: series.count, by: 2) {
            let part = Array(series[start..<min(start + 2, series.count)])
            for l in await together(part, Self.episodes) { if let l { out += l } else { silent += 1 } }
        }
        for start in stride(from: 0, to: films.count, by: 2) {
            let part = Array(films[start..<min(start + 2, films.count)]), answers = await together(part, Self.home)
            for (m, a) in zip(part, answers) {
                let before = kept.waiting[m.id]
                guard let a else { silent += 1; waiting[m.id] = before; continue }
                if a.out {
                    // Earlier than it was promised, or it never was. On the promised day the notification came by itself.
                    if let before, before.isEmpty || before > today { arrived.append(m) }
                } else {
                    waiting[m.id] = a.day ?? ""
                    if let d = a.day { out.append(.init(match: m, day: d, what: "לצפייה בבית")) }
                }
            }
        }
        guard silent * 2 <= series.count + films.count else { return }          // no net: what is known stays
        out.sort { ($0.day ?? "9") < ($1.day ?? "9") }
        kept = Kept(items: out, waiting: waiting, date: Date(), asked: asked)
        items = out
        if let d = try? JSONEncoder().encode(kept) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: file, options: .atomic)
        }
        if !quiet { await permission() }
        await schedule()
        for m in arrived where Self.on(Self.filmsKey) {
            await add("pop.here.\(m.id)", title: "\(m.title) הגיע לצפייה בבית", body: "הסרט ששמרת ברשימה כבר זמין.", m, UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false))
        }
    }

    private func together<T: Sendable>(_ list: [MediaMatch], _ f: @escaping @MainActor (MediaMatch) async -> T?) async -> [T?] {
        let work = list.map { m in Task { @MainActor in await f(m) } }
        var out: [T?] = []
        for w in work { out.append(await w.value) }
        return out
    }

    nonisolated static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// The episodes that have a date, for the next five weeks. nil: no answer.
    private static func episodes(_ m: MediaMatch) async -> [Item]? {
        guard let id = m.tmdb, let d = await TMDB.get("/tv/\(id)?language=he-IL") else { return nil }
        guard let next = d["next_episode_to_air"] as? [String: Any], let season = next["season_number"] as? Int, let first = next["episode_number"] as? Int, let date = next["air_date"] as? String else { return [] }
        // On American television it is evening when here it is already the next morning. The streaming services bring it on the day itself.
        let services: Set<Int> = [213, 2552, 1024, 2739, 453, 3186, 4330, 3353]
        let networks = (d["networks"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? Int }
        let late = (d["origin_country"] as? [String] ?? []).contains("US") && !networks.isEmpty && services.isDisjoint(with: networks)
        func here(_ s: String) -> String? {
            Board.date(s).flatMap { Calendar.current.date(byAdding: .day, value: late ? 1 : 0, to: $0) }.map(day)
        }
        let limit = day(Date().addingTimeInterval(35 * 86400)), today = day(Date())
        var list = (await Episodes.load(show: id, season: season) ?? []).filter { $0.number >= first && ($0.date ?? "") >= date }
        if list.isEmpty { list = [Episode(season: season, number: first, name: Episodes.realName(next["name"] as? String), date: date)] }
        var out: [Item] = []
        for (d, l) in Dictionary(grouping: list, by: { $0.date ?? "" }).sorted(by: { $0.key < $1.key }) {
            guard let at = here(d), at >= today, at <= limit || out.isEmpty, let e = l.min(by: { $0.number < $1.number }) else { continue }
            let place = season > 1 ? "עונה \(season) " : ""
            let what = l.count > 1 ? (e.number == 1 ? "עונה \(season) · \(l.count) פרקים" : "\(place)פרקים \(e.number)–\(l.map(\.number).max() ?? e.number)") : e.number == 1 ? "עונה \(season) מתחילה" : "\(place)פרק \(e.number)"
            out.append(.init(match: m, day: at, what: what, name: l.count > 1 ? nil : e.name))
        }
        return out
    }

    private static func home(_ m: MediaMatch) async -> (out: Bool, day: String?)? {
        guard let id = m.tmdb, let d = await TMDB.get("/movie/\(id)?language=he-IL&append_to_response=release_dates") else { return nil }
        let h = Novelty.atHome(d["release_dates"])
        return (h.out, h.next)
    }

    // MARK: notifications

    /// Asked once, and only when there is already something to tell about.
    private func permission() async {
        guard !items.isEmpty, PlayerCenter.shared.request == nil, UIApplication.shared.applicationState == .active else { return }
        let c = UNUserNotificationCenter.current()
        if await c.notificationSettings().authorizationStatus == .notDetermined { _ = try? await c.requestAuthorization(options: [.alert, .sound]) }
    }

    /// All of them anew: a date may have moved, or a title was taken off the list.
    func schedule() async {
        let c = UNUserNotificationCenter.current()
        let old = await c.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("pop.day.") }
        c.removePendingNotificationRequests(withIdentifiers: old)
        var n = 0
        for i in items where n < 40 && Self.on(i.match.type == "series" ? Self.seriesKey : Self.filmsKey) {
            guard let d = i.day.flatMap(Board.date), var at = Optional(Calendar.current.dateComponents([.year, .month, .day], from: d)) else { continue }
            at.hour = 18
            guard let when = Calendar.current.date(from: at), when > Date() else { continue }
            n += 1
            let film = i.match.type == "movie"
            await add("pop.day.\(i.id)", title: film ? "\(i.match.title) הגיע לצפייה בבית" : i.match.title,
                      body: film ? "הסרט ששמרת ברשימה אמור להיות זמין מהיום." : [i.what, i.name].compactMap { $0 }.joined(separator: " · "),
                      i.match, UNCalendarNotificationTrigger(dateMatching: at, repeats: false))
        }
    }

    func add(_ id: String, title: String, body: String, _ m: MediaMatch, _ when: UNNotificationTrigger, link: String? = nil) async {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.userInfo = ["url": link ?? "popcorntv://title/\(m.type)/\(m.tmdb ?? 0)"]
        if let u = m.poster, let i = await Pictures.shared.load(u), let d = i.jpegData(compressionQuality: 0.85) {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")       // the system takes the file to itself
            if (try? d.write(to: f)) != nil, let a = try? UNNotificationAttachment(identifier: "poster", url: f) { c.attachments = [a] }
        }
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: when))
    }

    // MARK: while the app is closed

    /// iOS decides when, and whether at all.
    static func askForTime() {
        let r = BGAppRefreshTaskRequest(identifier: task)
        r.earliestBeginDate = Date().addingTimeInterval((Expect.shared.items.isEmpty ? 9 : 1.5) * 3600)
        try? BGTaskScheduler.shared.submit(r)
    }
    func behind() async {
        Self.askForTime()
        await Expect.shared.look(behind: true)
        await refresh(quiet: true)
        await WidgetFeed.shared.update()
    }
}

/// A tap on a notification opens its title.
final class AlertTaps: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AlertTaps()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let u = (response.notification.request.content.userInfo["url"] as? String).flatMap { URL(string: $0) }
        Task { @MainActor in if let u { Routes.open(u) } }
        done()
    }
}

struct AlertsPage: View {
    @ObservedObject private var ahead = Ahead.shared
    @ObservedObject private var expect = Expect.shared
    @AppStorage(Ahead.seriesKey) private var series = true
    @AppStorage(Ahead.filmsKey) private var films = true
    @State private var status = UNAuthorizationStatus.authorized
    @Environment(\.scenePhase) private var phase

    var body: some View {
        SettingsForm {
            if status == .notDetermined {
                Section { Button("לאשר התראות") { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]); await look(); await ahead.schedule() } } }
            } else if status == .denied {
                Section {
                    Button("לפתוח את הגדרות האייפון") { if let u = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(u) } }
                } footer: { Text("ההתראות של פופקורן כבויות במכשיר.") }
            }
            Section {
                Toggle("פרק חדש בסדרה שלי", isOn: $series)
                Toggle("סרט ששמרתי הגיע לבית", isOn: $films)
            } footer: { Text("ב-18:00 ביום שבו זה אמור להיות זמין. התאריכים מגיעים מ-TMDB.") }
            if !expect.items.isEmpty {
                Section {
                    ForEach(expect.items) { i in
                        LabeledContent(i.match.title) { Text(i.what) }
                            .swipeActions { Button("הסרה", role: .destructive) { expect.drop(i.id) } }
                    }
                } header: { Text("מחכה למקור") } footer: { Text("נבדק כשהאפליקציה פתוחה, וברקע כמה פעמים ביום. את השעות קובע iOS. החלקה הצידה מסירה.") }
            }
            if !ahead.items.isEmpty {
                Section("מה מתקרב") {
                    ForEach(ahead.items.prefix(20)) { i in
                        LabeledContent {
                            Text(i.day.map { Board.words($0, from: Date()) } ?? "")
                        } label: {
                            Text(i.match.title).lineLimit(1)
                            Text(i.what)
                        }
                    }
                }
            }
        }
        .navigationTitle("התראות")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: phase) { await look() }
        .onChange(of: [series, films]) { _, _ in Task { await ahead.schedule() } }
    }
    private func look() async { status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
}
