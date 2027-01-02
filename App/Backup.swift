import Security
import SwiftUI
import UniformTypeIdentifiers

/// The lists, what was watched and where it stopped, and the choices. Not the addresses of the add-ons: they hold personal keys, and stay in the keychain only.
/// One copy lies in the phone's keychain, where it can outlive the app, and one in the owner's Google Drive.
struct Backup: Codable {
    struct Vote: Codable { let match: MediaMatch, vote: Taste.Vote?, date: Date }
    struct Star: Codable { let match: MediaMatch, on: Bool, date: Date }
    var version = 1
    var date = Date()
    var watched: [String: Watched.Entry]
    var votes: [Vote]
    var stars: [Star]
    var recent: [MediaMatch]
    var gone: [String: Date]
    var last: [String: String]          // the last episode of each series
    var choices: Data?

    private static let kept = ["watchKind", "homeLook", "goOnLook", "seriesLook", "homeTrailers", "genreMood", "posterNames", "downloadWifi", "downloadLimit", "downloadTidy", "downloadNext", "liked.titles", "liked.traits", "shelfOrder", "shelfHidden", "filterOrder", "filterHidden", "subtitleLanguage", "subtitleStyle", "autoNext", "skipIntro", "autoSource", "autoSync", "autoFloat", "playBehind",
                               "originalSound", "mostLines", "mostLinesMobile", "jump", "smartSources", "smartWait", "preferImax", "dubOverPicture", "autoTranslate", "translateMaker", "sourceRules", "popcornShow", "popSound", "subtitleOwn", Ahead.seriesKey, Ahead.filmsKey]

    @MainActor static func now() -> Backup {
        let d = UserDefaults.standard, all = d.dictionaryRepresentation()
        let choices = all.filter { kept.contains($0.key) || $0.key.hasPrefix("buzz") }
        return Backup(watched: Watched.shared.entries,
                      votes: Taste.shared.since(.distantPast).map { .init(match: $0.match, vote: $0.vote, date: $0.date) },
                      stars: Favorites.shared.since(.distantPast).map { .init(match: $0.match, on: $0.on, date: $0.date) },
                      recent: RecentTitles.shared.items, gone: RecentTitles.shared.gone,
                      last: all.filter { $0.key.hasPrefix("lastEpisode.") }.compactMapValues { $0 as? String },
                      choices: try? PropertyListSerialization.data(fromPropertyList: choices, format: .binary, options: 0))
    }
    var empty: Bool { watched.isEmpty && votes.isEmpty && stars.isEmpty }

    /// Nothing here is lost: the two are joined, and of each title the later counts.
    @MainActor func restore(choices mine: Bool) {
        for (k, v) in last where k.hasPrefix("lastEpisode.") {
            // Another device may have gone further since.
            let id = "series:" + k.dropFirst(12), here = Watched.shared.entries[id]?.last ?? .distantPast, there = watched[id]?.last ?? .distantPast
            if there > here || UserDefaults.standard.string(forKey: k) == nil { UserDefaults.standard.set(v, forKey: k) }
        }
        Taste.shared.merge(votes.map { (match: $0.match, vote: $0.vote, date: $0.date) })
        for s in stars { Favorites.shared.merge(s.match, on: s.on, date: s.date) }
        RecentTitles.shared.bring(recent, gone: gone)
        Watched.shared.restore(watched)
        guard mine, let choices, let p = try? PropertyListSerialization.propertyList(from: choices, format: nil) as? [String: Any] else { return }
        for (k, v) in p where Self.kept.contains(k) || k.hasPrefix("buzz") { UserDefaults.standard.set(v, forKey: k) }
    }

    private func packed() -> Data? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return (try? e.encode(self)).flatMap { try? ($0 as NSData).compressed(using: .lzfse) as Data }
    }
    static func open(_ d: Data) -> Backup? {
        let j = JSONDecoder()
        j.dateDecodingStrategy = .secondsSince1970
        return (try? (d as NSData).decompressed(using: .lzfse) as Data).flatMap { try? j.decode(Backup.self, from: $0) }
    }

    // MARK: where it lies

    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "popcorn.backup", kSecAttrAccount as String: "lists"]
    private static func inPhone() -> Data? {
        var out: AnyObject?
        return SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    private static func toPhone(_ d: Data) {
        let new: [String: Any] = [kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, new as CFDictionary) == errSecItemNotFound { SecItemAdd(query.merging(new) { $1 } as CFDictionary, nil) }
    }

    /// The first start of a new installation, before any page is made.
    @MainActor static func wake() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "backup.awake") else { return }
        d.set(true, forKey: "backup.awake")
        guard Watched.shared.entries.isEmpty, Taste.shared.entries.isEmpty, Favorites.shared.items.isEmpty, let b = inPhone().flatMap(open) else { return }
        b.restore(choices: true)
    }

    enum Trouble: LocalizedError {
        case unreadable
        var errorDescription: String? { "זה לא קובץ גיבוי של פופקורן." }
    }

    /// `all`: also to Google Drive, now. Otherwise it gets there once in six hours.
    @MainActor static func save(all: Bool = false) async throws {
        let b = now()
        if !b.empty, let d = b.packed() { toPhone(d) }
        let u = UserDefaults.standard, last = u.object(forKey: "backup.date") as? Date ?? .distantPast
        guard Drive.ready, Drive.shared.on, all || Date().timeIntervalSince(last) > 6 * 3600 else { return }
        try await Drive.shared.exchange { old in
            if !old.isEmpty {
                // A file that can't be read, perhaps of a newer version, is not written over.
                guard let there = Backup.open(old) else { throw Trouble.unreadable }
                there.restore(choices: false)
            }
            let mine = now()
            return mine.empty ? nil : mine.packed()
        }
        u.set(Date(), forKey: "backup.date")
    }

    /// A file to send by hand, to Drive or anywhere.
    @MainActor static func export() -> URL? {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(Drive.file)
        guard let d = now().packed(), (try? d.write(to: u, options: .atomic)) != nil else { return nil }
        return u
    }
    @MainActor static func read(_ file: URL) throws {
        let open = file.startAccessingSecurityScopedResource()
        defer { if open { file.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: file), let b = Backup.open(d) else { throw Trouble.unreadable }
        b.restore(choices: true)
    }
}

struct BackupPage: View {
    @ObservedObject private var drive = Drive.shared
    @State private var date = UserDefaults.standard.object(forKey: "backup.date") as? Date
    @State private var file: URL?
    @State private var picking = false
    @State private var busy = false
    @State private var said: String?
    @State private var good = true

    var body: some View {
        SettingsForm {
            if Drive.ready {
                Section {
                    if drive.on {
                        LabeledContent("גוגל דרייב", value: date.map { "גובה " + $0.formatted(.relative(presentation: .named).locale(Locale(identifier: "he"))) } ?? "מחובר")
                        Button("לגבות עכשיו") { run("הגיבוי נשמר בגוגל דרייב") { try await Backup.save(all: true) } }
                        Button("ניתוק מגוגל", role: .destructive) { drive.signOut() }
                    } else {
                        Button("להתחבר לגוגל דרייב") { run("מחובר. הגיבוי נשמר.") { try await drive.signIn(); try await Backup.save(all: true) } }
                    }
                } footer: {
                    Text("פופקורן שומר שם קובץ אחד לבד, ורואה רק אותו. אייפון ואייפד שמחוברים לאותו חשבון ממשיכים מאותו גיבוי. אם כבר יש שם גיבוי, הוא מצטרף למה שיש כאן.")
                }
            }
            Section {
                if let file { ShareLink(item: file) { Text("לשמור קובץ בדרייב") } }
                Button("לשחזר מקובץ") { picking = true }
            } header: { Text("ידני") } footer: {
                Text("נשמרים: הרשימה שלי, המועדפים, מה שאהבת, מה שראית ואיפה עצרת, וההגדרות. מה שכבר נמצא כאן לא נמחק.\n\nהקישורים של התוספים לא נכנסים לגיבוי, כי יש בהם מפתחות אישיים.")
            }
            if busy { Section { ProgressView().frame(maxWidth: .infinity) } } else if let said { Section { Text(said).foregroundStyle(good ? Color.green : .red) } }
        }
        .disabled(busy)
        .navigationTitle("גיבוי ושחזור")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { file = Backup.export() }
        .pickFile($picking) { u in
            run("שוחזר") { try Backup.read(u) }
        }
    }

    private func run(_ done: String, _ work: @escaping @MainActor () async throws -> Void) {
        said = nil
        busy = true
        Task { @MainActor in
            do { try await work(); good = true; said = done } catch { good = false; said = error.localizedDescription }
            busy = false
            date = UserDefaults.standard.object(forKey: "backup.date") as? Date
            file = Backup.export()
        }
    }
}
