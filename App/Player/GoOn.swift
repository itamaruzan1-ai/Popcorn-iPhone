import SwiftUI

/// From where one goes on: the same episode in the middle, or the one after it when it was finished.
@MainActor
enum GoOn {
    static func spot(_ m: MediaMatch, _ e: Episode?) -> Watched.Spot? { Watched.shared.entries[m.id]?.spots[Watched.part(e)] }
    static func finished(_ m: MediaMatch, _ e: Episode?) -> Bool { (spot(m, e)?.share ?? 0) >= Watched.Entry.enough }

    /// "נשארו 22 דק׳", only for what stopped in the middle.
    static func left(_ m: MediaMatch, _ e: Episode?) -> String? {
        guard Watched.shared.spot(m, e) > 0, let s = spot(m, e) else { return nil }
        let n = max(1, Int(((s.length - s.at) / 60).rounded()))
        return n == 1 ? "נשארה דקה" : "נשארו \(n) דק׳"
    }

    /// nil: this series was never opened.
    static func episode(_ m: MediaMatch) async -> Episode? {
        guard let id = m.tmdb, let last = Episodes.last(show: id) else { return nil }
        let list = await Episodes.load(show: id, season: last.season) ?? [], here = list.first { $0.number == last.number } ?? last
        guard finished(m, last) else { return here }
        if let n = list.first(where: { $0.number > last.number }) { return n.aired ? n : here }
        if !list.isEmpty, let n = await Episodes.load(show: id, season: last.season + 1)?.first, n.aired { return n }
        return here
    }
}

/// What stands on the main key of a title: "הפעלה", or from where it goes on.
struct GoOnLabel: View {
    let match: MediaMatch
    let busy: Bool
    @ObservedObject private var watched = Watched.shared
    @State private var next: Episode?

    private var words: (String, String?) {
        guard !busy else { return ("פותח…", nil) }
        guard match.type == "series" else { return GoOn.left(match, nil).map { ("המשך צפייה", $0) } ?? ("הפעלה", nil) }
        guard let e = next else { return ("הפעלה", nil) }
        let name = e.season > 1 ? "עונה \(e.season) פרק \(e.number)" : "פרק \(e.number)"
        if let left = GoOn.left(match, e) { return ("המשך צפייה", "\(name) · \(left)") }
        let last = match.tmdb.flatMap { Episodes.last(show: $0) }
        return (last.map { $0.id != e.id } == true ? "הפרק הבא" : "הפעלה", name)
    }

    var body: some View {
        let w = words
        VStack(spacing: 0) {
            Text(w.0).font(.system(size: w.1 == nil ? 18 : 16, weight: .bold))
            if let more = w.1 { Text(more).font(.system(size: 12, weight: .semibold)).opacity(0.6) }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(.bottom, w.0 == "המשך צפייה" ? 6 : 0)          // the line of the progress is under it
        .task(id: watched.stamp) { if match.type == "series" { next = await GoOn.episode(match) } }
    }
}

/// On the picture of an episode: how far it was watched.
struct EpisodeProgress: View {
    let match: MediaMatch
    let episode: Episode
    @ObservedObject private var watched = Watched.shared

    var body: some View {
        if GoOn.finished(match, episode) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .heavy)).foregroundStyle(.black)
                .frame(width: 20, height: 20).background(Circle().fill(.white))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(7)
                .accessibilityLabel("נצפה")
        } else if GoOn.left(match, episode) != nil, let s = GoOn.spot(match, episode) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.3))
                    Capsule().fill(.white).frame(width: max(4, g.size.width * s.share))
                }
            }
            .frame(height: 4).padding(.horizontal, 9).padding(.bottom, 7)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .environment(\.layoutDirection, .leftToRight)       // as the film's own bar
        }
    }
}

/// Inside the main key of a title, at its bottom: how far it was watched. It lies over the key and takes no room of its own.
struct WatchBar: View {
    let match: MediaMatch
    @ObservedObject private var watched = Watched.shared
    @State private var next: Episode?

    private var share: Double? {
        guard match.type != "series" || next != nil, GoOn.left(match, next) != nil else { return nil }
        return GoOn.spot(match, next)?.share
    }

    var body: some View {
        ZStack {
            if let share {
                Capsule().fill(Color(white: 0.84))
                    .overlay {
                        GeometryReader { g in
                            Capsule().fill(Color(white: 0.16)).frame(width: max(3, g.size.width * min(1, share)))
                        }
                    }
                    .frame(height: 2.5)
                    .environment(\.layoutDirection, .leftToRight)       // as the film's own bar
                    .transition(.opacity)
                    .accessibilityLabel("נצפו \(Int(share * 100)) אחוז")
            }
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 6)
        .allowsHitTesting(false)
        .task(id: watched.stamp) { if match.type == "series" { next = await GoOn.episode(match) } }
    }
}

/// What the add-ons have for a title: the best picture, and whether there is a Hebrew dub. Only files that were recognized as this very film or episode count.
@MainActor
final class Offers: ObservableObject {
    static let shared = Offers()
    struct Offer: Codable, Equatable {
        var text: String?           // what the best file says of itself
        var dub = false
        var date = Date()
    }
    @Published private var known: [String: Offer] = [:]
    private let file = URL.cachesDirectory.appendingPathComponent("offers.json")

    init() { if let d = try? Data(contentsOf: file), let k = try? JSONDecoder().decode([String: Offer].self, from: d) { known = k } }

    private static func key(_ m: MediaMatch, _ e: Episode?) -> String { m.id + "#" + Watched.part(e) }
    subscript(_ m: MediaMatch, _ e: Episode?) -> Offer? { known[Self.key(m, e)] }

    func note(_ m: MediaMatch, _ e: Episode?, _ sources: [Source], names: [String]) {
        let sure = sources.filter { s in
            !s.facts.fake && !s.facts.slow
                && Naming.check(s.file, names: names, year: m.year.flatMap { Int($0.prefix(4)) }, season: e?.season, episode: e?.number) == .right
        }
        guard !sure.isEmpty else { return }
        func worth(_ s: Source) -> (Int, Int, Int) {
            (s.facts.lines, s.facts.hdr == "Dolby Vision" ? 3 : s.facts.hdr == "HDR10+" ? 2 : s.facts.hdr == nil ? 0 : 1, s.facts.sound == "Atmos" ? 2 : s.facts.sound == nil ? 0 : 1)
        }
        // One file and not a mixture: what is written here can really be played together.
        let top = sure.max { worth($0) < worth($1) }
        known[Self.key(m, e)] = Offer(text: top.map { [$0.title, $0.detail, $0.filename ?? ""].joined(separator: " ") }, dub: sure.contains { $0.facts.dub })
        if known.count > 500 { for (k, _) in known.sorted(by: { $0.value.date < $1.value.date }).prefix(150) { known[k] = nil } }
        let known = known, file = file
        Task.detached(priority: .background) { if let d = try? JSONEncoder().encode(known) { try? d.write(to: file, options: .atomic) } }
    }

    /// Asked once a day for a title, and only when someone stays on its page. A film that is then played starts sooner: the answers are here already.
    func look(_ m: MediaMatch, _ e: Episode?) async {
        if let k = self[m, e], Date().timeIntervalSince(k.date) < 86400 { return }
        guard AddonStore.shared.addons.contains(where: \.on), let id = m.tmdb else { return }
        let kind = m.type == "series" ? "tv" : "movie"
        guard let d = await TMDB.get("/\(kind)/\(id)?append_to_response=external_ids"), !Task.isCancelled else { return }
        let imdb = m.imdb ?? (d["external_ids"] as? [String: Any])?["imdb_id"] as? String
        let ids = [imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }, "tmdb:\(id)"].compactMap { $0 }.map { r in r + (e.map { ":\($0.season):\($0.number)" } ?? "") }
        let names = [m.title] + ["title", "name", "original_title", "original_name"].compactMap { d[$0] as? String }
        var all: [Source] = []
        for a in AddonStore.shared.early(type: m.type, ids: ids) {
            all += await a.value.sources
            if Task.isCancelled { return }
            note(m, e, all, names: names)
        }
    }
}

struct OfferLine: View {
    let match: MediaMatch
    @ObservedObject private var offers = Offers.shared
    @State private var next: Episode?

    var body: some View {
        let o = offers[match, next]
        HStack(spacing: 10) {
            if let t = o?.text { Badges(facts: .init(t)) }
            if o?.dub == true {
                HStack(spacing: 4) {
                    Image("Speaking").renderingMode(.template).resizable().scaledToFit().frame(height: 11).accessibilityHidden(true)
                    Text("דיבוב עברי").font(.system(size: 10, weight: .bold)).fixedSize()
                }
                .foregroundStyle(.white.opacity(0.9))
                .environment(\.layoutDirection, .rightToLeft)          // the head on the right, and it speaks toward the words
                    .padding(.horizontal, 6).frame(height: 17)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.4), lineWidth: 0.7))
            }
        }
        .frame(height: 17, alignment: .leading)
        .padding(.top, -8).padding(.bottom, -6)         // nearer to its neighbours than they are to each other; the place is kept: the keys under it don't move when they come
        .animation(.easeInOut(duration: 0.35), value: o)
        .task {
            if match.type == "series" { next = await GoOn.episode(match) ?? Episode(season: 1, number: 1) }
            try? await Task.sleep(nanoseconds: 900_000_000)
            if !Task.isCancelled { await offers.look(match, next) }
        }
    }
}
