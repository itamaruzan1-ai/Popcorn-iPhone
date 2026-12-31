import Security
import SwiftUI
import UniformTypeIdentifiers

/// The lists, what was watched and where it stopped, and the choices. Not the addresses of the add-ons: they hold personal keys, and stay in the keychain only.
/// One copy lies in the phone's keychain, where it can outlive the app, and one in a folder that the owner chose.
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

    private static let kept = ["watchKind", "shelfOrder", "shelfHidden", "filterOrder", "filterHidden", "subtitleLanguage", "subtitleStyle", "autoNext", "autoSource", "autoSync", "autoFloat", "playBehind",
                               "originalSound", "mostLines", "mostLinesMobile", "jump", "smartSources", "smartWait", "preferImax", "dubOverPicture", "sourceRules", Ahead.seriesKey, Ahead.filmsKey]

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
        for (k, v) in last where k.hasPrefix("lastEpisode.") && (UserDefaults.standard.string(forKey: k) == nil) { UserDefaults.standard.set(v, forKey: k) }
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
        case unreadable, folder
        var errorDescription: String? { self == .unreadable ? "זה לא קובץ גיבוי של פופקורן." : "אין גישה לתיקייה. צריך לבחור אותה שוב." }
    }
    @MainActor static var name: String { "Popcorn \(Pad.on ? "iPad" : "iPhone").popcornbackup" }

    @MainActor static var folder: URL? {
        guard let d = UserDefaults.standard.data(forKey: "backup.folder") else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: d, bookmarkDataIsStale: &stale)
    }

    /// `all`: also to the folder, now. Otherwise the folder gets it once in half a day.
    @MainActor static func save(all: Bool = false) async throws {
        let b = now()
        guard !b.empty, let d = b.packed() else { return }
        toPhone(d)
        let u = UserDefaults.standard, last = u.object(forKey: "backup.date") as? Date ?? .distantPast
        guard u.data(forKey: "backup.folder") != nil, all || Date().timeIntervalSince(last) > 12 * 3600 else { return }
        guard let folder else { throw Trouble.folder }
        let file = folder.appendingPathComponent(name)
        try await Task.detached {
            let open = folder.startAccessingSecurityScopedResource()
            defer { if open { folder.stopAccessingSecurityScopedResource() } }
            do { try d.write(to: file, options: .atomic) } catch { throw Trouble.folder }
        }.value
        u.set(Date(), forKey: "backup.date")
    }

    /// A folder for the copies. One that is there already is taken in first, so that a new installation doesn't write over it.
    @MainActor static func choose(_ folder: URL) async throws {
        let open = folder.startAccessingSecurityScopedResource()
        defer { if open { folder.stopAccessingSecurityScopedResource() } }
        guard let mark = try? folder.bookmarkData() else { throw Trouble.folder }
        if let d = try? Data(contentsOf: folder.appendingPathComponent(name)), let old = Backup.open(d) { old.restore(choices: false) }
        UserDefaults.standard.set(mark, forKey: "backup.folder")
        try await save(all: true)
    }
    @MainActor static func read(_ file: URL) throws {
        let open = file.startAccessingSecurityScopedResource()
        defer { if open { file.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: file), let b = Backup.open(d) else { throw Trouble.unreadable }
        b.restore(choices: true)
    }
}

struct BackupPage: View {
    @AppStorage("backup.folder") private var mark: Data?
    @State private var date = UserDefaults.standard.object(forKey: "backup.date") as? Date
    @State private var picking = false
    @State private var folder = true            // or a file to bring back
    @State private var said: String?
    @State private var good = true

    var body: some View {
        Form {
            Section {
                Button(mark == nil ? "לבחור תיקייה לגיבוי" : "להחליף תיקייה") { folder = true; picking = true }
                if mark != nil {
                    LabeledContent("תיקייה", value: Backup.folder?.lastPathComponent ?? "לא נמצאה")
                    if let date { LabeledContent("גובה", value: date.formatted(.relative(presentation: .named).locale(Locale(identifier: "he")))) }
                    Button("לגבות עכשיו") { run("הגיבוי נשמר") { try await Backup.save(all: true) } }
                    Button("להפסיק לגבות לתיקייה", role: .destructive) { mark = nil }
                }
            } header: { Text("גיבוי לקבצים") } footer: {
                Text("כדאי תיקייה ב-iCloud Drive. מאז פופקורן שומר שם עותק לבד, פעם בחצי יום לכל היותר.")
            }
            Section {
                Button("לשחזר מקובץ") { folder = false; picking = true }
            } footer: {
                Text("נשמרים: הרשימה שלי, המועדפים, מה שאהבת, מה שראית ואיפה עצרת, וההגדרות. מה שכבר נמצא כאן לא נמחק.\n\nהקישורים של התוספים לא נכנסים לקובץ, כי יש בהם מפתחות אישיים.\n\nעותק נוסף נשמר במחזיק המפתחות של המכשיר. אם פופקורן נמחק והותקן שוב, הוא מנסה לשחזר ממנו לבד. אם האפליקציה נחתמה בתעודה אחרת, רק הקובץ יעזור.")
            }
            if let said { Section { Text(said).foregroundStyle(good ? Color.green : .red) } }
        }
        .navigationTitle("גיבוי")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: folder ? [.folder] : [.item]) { r in
            guard let u = try? r.get() else { return }
            if folder { run("הגיבוי נשמר") { try await Backup.choose(u) } } else { run("שוחזר") { try Backup.read(u) } }
        }
    }

    private func run(_ done: String, _ work: @escaping @MainActor () async throws -> Void) {
        said = nil
        Task { @MainActor in
            do { try await work(); good = true; said = done } catch { good = false; said = error.localizedDescription }
            date = UserDefaults.standard.object(forKey: "backup.date") as? Date
        }
    }
}
