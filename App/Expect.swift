import SwiftUI
import UserNotifications

/// What had no source when the owner wanted to watch it, and he asked to be told. The add-ons are really asked again: when the app is open, and in the
/// background whenever iOS gives it a moment. Once there is something that can be played, a notification opens it.
@MainActor
final class Expect: ObservableObject {
    static let shared = Expect()

    struct Item: Codable, Identifiable, Equatable {
        var id: String { Expect.key(match, season, number) }
        let match: MediaMatch
        let season: Int?, number: Int?
        let ids: [String]               // as the add-ons know it
        var since = Date()
        var looked = Date()
        var what: String { season.flatMap { s in number.map { "עונה \(s) · פרק \($0)" } } ?? "סרט" }
    }

    @Published private(set) var items: [Item] = []
    private var busy = false
    private let file = URL.applicationSupportDirectory.appending(path: "expect.json")

    init() {
        if let d = try? Data(contentsOf: file), let l = try? JSONDecoder().decode([Item].self, from: d) { items = l }
    }
    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: file, options: .atomic) }
    }
    nonisolated static func key(_ m: MediaMatch, _ season: Int?, _ number: Int?) -> String { m.id + (season.flatMap { s in number.map { ":\(s):\($0)" } } ?? "") }

    func waits(_ m: MediaMatch, _ e: Episode?) -> Bool { items.contains { $0.id == Self.key(m, e?.season, e?.number) } }

    /// false: the notifications of the app are off in the phone, so there is no promise to give.
    func add(_ m: MediaMatch, _ e: Episode?, ids: [String]) async -> Bool {
        let c = UNUserNotificationCenter.current()
        if await c.notificationSettings().authorizationStatus == .notDetermined { _ = try? await c.requestAuthorization(options: [.alert, .sound]) }
        let now = await c.notificationSettings().authorizationStatus
        guard now == .authorized || now == .provisional || now == .ephemeral else { return false }
        if !waits(m, e) { items.insert(Item(match: m, season: e?.season, number: e?.number, ids: ids), at: 0); save() }
        Ahead.askForTime()
        return true
    }
    func drop(_ m: MediaMatch, _ e: Episode?) { drop(Self.key(m, e?.season, e?.number)) }
    func drop(_ id: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        save()
    }

    /// The one that wasn't looked for the longest comes first. In the background there are only seconds, so only a few each time.
    func look(behind: Bool = false) async {
        guard !busy, !items.isEmpty else { return }
        busy = true
        defer { busy = false }
        let due = items.filter { Date().timeIntervalSince($0.looked) > 30 * 60 }.sorted { $0.looked < $1.looked }.prefix(behind ? 2 : 8)
        for i in due {
            guard let found = await AddonStore.shared.has(type: i.match.type, ids: i.ids, wait: behind ? 9 : 30), !Task.isCancelled else { continue }       // no answer says nothing
            guard let n = items.firstIndex(where: { $0.id == i.id }) else { continue }       // taken off meanwhile
            items[n].looked = Date()
            if found {
                items.remove(at: n)
                var link = "popcorntv://play/\(i.match.type)/\(i.match.tmdb ?? 0)"
                if let s = i.season, let e = i.number { link += "?s=\(s)&e=\(e)" }
                await Ahead.shared.add("pop.source.\(i.id)", title: i.match.title, body: i.season == nil ? "נמצא מקור. אפשר לצפות עכשיו." : "\(i.what): נמצא מקור. אפשר לצפות עכשיו.",
                                       i.match, UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false), link: link)
            }
            save()
        }
    }
}
