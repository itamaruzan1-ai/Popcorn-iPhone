import SwiftUI

/// What a long press on a poster shows over its menu: the wide picture, which turns into the trailer, and a few words.
struct PosterPeek: View {
    let match: MediaMatch
    @State private var wide: URL?
    @State private var facts = ""
    @State private var story: String?
    @State private var rating: Double?

    private static var width: CGFloat {
        let s = UIScreen.main.bounds.size
        return Pad.on ? 520 : min(s.width, s.height) - 32
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TeaserStage(match: match, picture: wide, live: true, wait: 0.5, quiet: true)
                .frame(width: Self.width, height: Self.width * 9 / 16)
            VStack(alignment: .leading, spacing: 7) {
                Text(match.title).font(.system(size: 19, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                HStack(spacing: 8) {
                    if let rating, rating > 0 {
                        HStack(spacing: 4) { Image(systemName: "star.fill"); Text(String(format: "%.1f", rating)) }.foregroundStyle(.yellow)
                    }
                    Text(facts.isEmpty ? match.year ?? " " : facts).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                .font(.system(size: 14, weight: .medium))
                // The place of two lines is kept, so that nothing jumps when they come.
                Text(story ?? " ").font(.system(size: 14)).foregroundStyle(.white.opacity(0.85)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .padding(14)
        }
        .frame(width: Self.width, alignment: .leading)
        .background(Color(white: 0.11))
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
        .onAppear {
            wide = Turn.shared.wide(match.id).flatMap { URL(string: "https://image.tmdb.org/t/p/w780\($0)") }
            if let o = match.overview, !o.isEmpty { story = o }
        }
        .task {
            guard let id = match.tmdb, let d = await TMDB.get("/\(match.type == "series" ? "tv" : "movie")/\(id)?language=he-IL") else { return }
            if wide == nil, let b = d["backdrop_path"] as? String { wide = URL(string: "https://image.tmdb.org/t/p/w780\(b)") }
            if story == nil, let o = d["overview"] as? String, !o.isEmpty { story = o }
            rating = d["vote_average"] as? Double
            let genre = (d["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.prefix(2).joined(separator: ", ")
            var long: String?
            if let m = d["runtime"] as? Int, m > 0 { long = "\(m) דקות" }
            if let n = d["number_of_seasons"] as? Int, n > 0 { long = n == 1 ? "עונה אחת" : "\(n) עונות" }
            facts = [match.year, genre.isEmpty ? nil : genre, long].compactMap { $0 }.joined(separator: " · ")
        }
    }
}
