import SwiftUI

/// How the page of a series is arranged: as of a film, or the trailer on top and the episodes right there under it.
enum SeriesLook: String, CaseIterable, Identifiable {
    case classic, open
    static let key = "seriesLook"
    var id: String { rawValue }
    var name: String { self == .classic ? "רגיל" : "פרקים למטה" }
}

/// Above, a picture that turns into the trailer and never scrolls away. Under it the details, and then the episodes, without asking for them.
struct SeriesPage<Faces: View>: View {
    let match: MediaMatch
    let busy: Bool
    let posterSpot: String?
    let posterVisible: Bool
    let backdrop: URL?
    let overview: String?
    let loaded: Bool
    let facts: [String]
    let rating: Double
    let genres: String
    let seasons: [Int]
    let names: [String]
    let alike: [MediaMatch]
    let another: ((MediaMatch, String) -> Void)?
    let play: (Episode?) -> Void
    @Binding var atTop: Bool
    @ViewBuilder let faces: () -> Faces

    private enum Part: String, CaseIterable { case episodes = "פרקים", alike = "דומים", people = "שחקנים" }
    @State private var part = Part.episodes
    @Environment(\.flyingSpot) private var flying
    @ObservedObject private var taste = Taste.shared
    @Namespace private var line

    private var parts: [Part] { Part.allCases.filter { $0 == .episodes || ($0 == .alike ? alike.count > 2 && another != nil : names.count > 2) } }
    private static var clock: CGFloat {
        (UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive } as? UIWindowScene)?.keyWindow?.safeAreaInsets.top ?? 50
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.black.frame(height: Self.clock)
            TeaserStage(match: match, picture: backdrop, live: posterVisible && flying == nil, logo: false, wait: 0.9)
                .frame(maxWidth: Pad.on ? 820 : .infinity)
                .frame(maxWidth: .infinity)
                .background(Color.black)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    head
                    keys
                    if let overview { MoreText(text: overview) }
                    else if !loaded { VStack(alignment: .leading, spacing: 10) { ForEach(0..<3, id: \.self) { _ in Shimmer().frame(height: 14) } } }
                    if !names.isEmpty {
                        Text("בהשתתפות: " + names.prefix(3).joined(separator: ", ")).font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    }
                    votes
                    tabs
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: Pad.on ? 820 : .infinity)
                .frame(maxWidth: .infinity)
                below.padding(.top, 6)
                    .frame(maxWidth: Pad.on ? 820 : .infinity)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 2 } action: { _, top in atTop = top }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var head: some View {
        HStack(alignment: .center, spacing: 14) {
            Poster(url: match.poster, points: 66).frame(width: 66, height: 99).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .opacity(posterVisible ? 1 : 0)
                .spot(posterSpot ?? "title.other")
            VStack(alignment: .leading, spacing: 5) {
                NewsLine(match: match)
                Text(match.title).font(.system(size: 24, weight: .bold)).lineLimit(2).minimumScaleFactor(0.75).accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    if rating > 0 { Label(String(format: "%.1f", rating), systemImage: "star.fill").foregroundStyle(.yellow) }
                    Text(([match.year].compactMap { $0 } + facts).joined(separator: " · ")).foregroundStyle(.white.opacity(0.75))
                }
                .font(.subheadline)
                if !genres.isEmpty { Text(genres).font(.system(size: 13)).foregroundStyle(.white.opacity(0.55)).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 16)
    }

    private var keys: some View {
        VStack(spacing: 10) {
            PlayKey(match: match, play: { play(nil) }) {
                HStack(spacing: 10) {
                    if busy { ProgressView().tint(.black) } else { Image(systemName: "play.fill") }
                    GoOnLabel(match: match, busy: busy)
                }
                .font(.system(size: 18, weight: .bold)).foregroundStyle(.black)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(Capsule().fill(.white))
                .overlay(alignment: .bottom) { WatchBar(match: match) }
            }
            .disabled(busy)
            Button { Handoff.shared.toTV(match) } label: {
                Label("הפעלה בטלוויזיה", systemImage: "tv").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 46).background(Capsule().fill(.white.opacity(0.15)))
            }
            .buttonStyle(TileStyle())
        }
    }

    private var last: Episode? { match.tmdb.flatMap { Episodes.last(show: $0) } }

    /// Few keys. The rest is under the three points.
    private var votes: some View {
        let vote = taste.vote(for: match)
        func set(_ v: Taste.Vote) { withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { taste.set(vote == v ? nil : v, for: match) } }
        return HStack(alignment: .top, spacing: 0) {
            key(vote == .want ? "checkmark" : "plus", "הרשימה שלי") { if vote != .want { Haptics.saved() } else { Haptics.tick() }; set(.want) }
            key(vote == .liked ? "hand.thumbsup.fill" : "hand.thumbsup", "אהבתי") { if vote != .liked { Haptics.liked() } else { Haptics.tick() }; set(.liked) }
            VStack(spacing: 1) {
                DownloadKey(match: match, episode: Downloads.shared[match, last] == nil ? nil : last, size: 35)
                Text("הורדה").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 2) {
                MoreKey(match: match, size: 34)
                Text("עוד").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 2)
    }
    private func key(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { face(symbol, name) }.buttonStyle(TileStyle())
    }
    private func face(_ symbol: String, _ name: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 21, weight: .medium)).foregroundStyle(.white).contentTransition(.symbolEffect(.replace)).frame(height: 31)
            Text(name).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var tabs: some View {
        HStack(spacing: 24) {
            ForEach(parts, id: \.self) { p in
                Button {
                    Haptics.tick()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { part = p }
                } label: {
                    VStack(spacing: 9) {
                        ZStack {
                            Color.clear.frame(height: 3.5)
                            if part == p { Rectangle().fill(Color(red: 0.87, green: 0.16, blue: 0.16)).frame(height: 3.5).matchedGeometryEffect(id: "line", in: line) }
                        }
                        Text(p.rawValue).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(part == p ? 1 : 0.5))
                    }
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(part == p ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.1)).frame(height: 0.7).padding(.horizontal, -20) }
    }

    @ViewBuilder private var below: some View {
        switch part {
        case .episodes:
            if let id = match.tmdb, !seasons.isEmpty {
                EpisodesView(show: id, seasons: seasons, busy: busy, scrollTo: { _ in }) { e in
                    Haptics.click()
                    play(e)
                }
                .environment(\.openTitle, match)
                .environment(\.episodeStories, true)
                .padding(.horizontal, 20)
            } else if loaded {
                Text("אין עדיין פרקים").foregroundStyle(.secondary).padding(.top, 24)
            } else { ProgressView().frame(maxWidth: .infinity).padding(.top, 24) }
        case .alike:
            LazyVGrid(columns: Pad.columns(10), spacing: 12) {
                ForEach(alike) { m in
                    let place = "more.\(match.id).\(m.id)"
                    Button { another?(m, place) } label: {
                        Color(white: 0.13).aspectRatio(2 / 3, contentMode: .fit)
                            .overlay { Poster(url: m.poster, points: Pad.size(115)) }
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .spot(place)
                    }
                    .buttonStyle(TileStyle())
                    .accessibilityLabel(m.title)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
        case .people: faces().padding(.top, 10)
        }
    }
}

private struct StoriesKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The list of episodes tells what each is about.
    var episodeStories: Bool {
        get { self[StoriesKey.self] }
        set { self[StoriesKey.self] = newValue }
    }
}
