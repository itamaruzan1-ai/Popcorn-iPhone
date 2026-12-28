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
