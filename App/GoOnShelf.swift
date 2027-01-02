import SwiftUI

/// How the shelf of what was begun looks: wide scenes, or posters with their keys right under them.
enum GoOnLook: String, CaseIterable, Identifiable {
    case wide, posters
    static let key = "goOnLook"
    var id: String { rawValue }
    var name: String { self == .wide ? "תמונות רחבות" : "פוסטרים עם כפתורים" }
}

struct GoOnRow: View {
    let id: String
    let title: String
    let items: [WideRow.Item]
    var drop: ((MediaMatch?) -> Void)?
    let open: (MediaMatch, String) -> Void
    let play: (MediaMatch) -> Void
    @AppStorage(GoOnLook.key) private var look = GoOnLook.wide
    @State private var asked: WideRow.Item?

    var body: some View {
        if look == .wide {
            WideRow(id: id, title: title, items: items, drop: drop, open: open, play: play)
        } else {
            posters.sheet(item: $asked) { i in
                GoOnSheet(item: i, drop: drop.map { d in { d(i.match) } }, open: { open(i.match, id + i.id) })
            }
        }
    }

    private var posters: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.title3.bold())
                if let drop {
                    Spacer(minLength: 8)
                    ClearKey(title: title) { drop(nil) }
                }
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(items) { i in
                        GoOnCard(item: i, spot: id + i.id, open: { open(i.match, id + i.id) }, play: { play(i.match) }, more: { Haptics.tick(); asked = i })
                            .scrollTransition(axis: .horizontal) { v, phase in
                                v.scaleEffect(phase.isIdentity ? 1 : 0.94).opacity(phase.isIdentity ? 1 : 0.6)
                            }
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .frame(height: GoOnCard.size.height)
        }
    }
}

/// The poster plays. Under it: how far it was watched, the page of the title, and everything else.
private struct GoOnCard: View {
    let item: WideRow.Item
    let spot: String
    let open: () -> Void
    let play: () -> Void
    let more: () -> Void

    static let width = Pad.size(112), foot: CGFloat = 44, line: CGFloat = 16
    static var size: CGSize { CGSize(width: width, height: width * 1.45 + line + foot) }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: play) { picture }
                .buttonStyle(TileStyle())
                .accessibilityLabel("המשך צפייה ב\(item.match.title)")
            bar.frame(height: Self.line)
            HStack(spacing: 0) {
                key("info.circle", "פרקים ומידע", open)
                Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 22)
                key("ellipsis", "עוד", more)
            }
            .frame(height: Self.foot)
        }
        .frame(width: Self.width)
        .background(Color(white: 0.1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var picture: some View {
        Color(white: 0.13)
            .frame(width: Self.width, height: Self.width * 1.45)
            .overlay { Poster(url: item.match.poster, points: Self.width) }
            .overlay {
                Image(systemName: "play.fill").font(.system(size: 19)).foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(.black.opacity(0.5)))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.2))
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .spot(spot)
            .contentShape(Rectangle())
    }

    private var bar: some View {
        let long = Self.width - 16
        return ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.3))
            if let p = item.progress { Capsule().fill(Color(red: 0.87, green: 0.16, blue: 0.16)).frame(width: max(4, long * p)) }
        }
        .frame(width: long, height: 4)
        .environment(\.layoutDirection, .leftToRight)       // as the film's own bar
        .accessibilityHidden(true)
    }

    private func key(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
                .rotationEffect(.degrees(symbol == "ellipsis" ? 90 : 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(TileStyle())
        .accessibilityLabel(name)
    }
}

/// What can be done with one of them.
private struct GoOnSheet: View {
    let item: WideRow.Item
    var drop: (() -> Void)?
    let open: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var taste = Taste.shared

    private var last: Episode? { item.match.type == "series" ? item.match.tmdb.flatMap { Episodes.last(show: $0) } : nil }

    var body: some View {
        let m = item.match, vote = taste.vote(for: m)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.title).font(.system(size: 21, weight: .bold)).lineLimit(2)
                    if !item.line.isEmpty { Text(item.line).font(.system(size: 14)).foregroundStyle(.white.opacity(0.55)) }
                }
                Spacer(minLength: 12)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 32, height: 32).background(Circle().fill(.white.opacity(0.16)))
                }
                .accessibilityLabel("סגירה")
            }
            .padding(.bottom, 12)
            row("info.circle", m.type == "series" ? "פרקים ומידע" : "מידע על הסרט") { leave(open) }
            row("arrow.counterclockwise", "התחלה מההתחלה") { leave { PlayerCenter.shared.play(m, episode: last, at: 0) } }
            row("tv", "הפעלה בטלוויזיה") { leave { Handoff.shared.toTV(m) } }
            row(vote == .liked ? "hand.thumbsup.fill" : "hand.thumbsup", vote == .liked ? "ביטול אהבתי" : "אהבתי") {
                if vote == .liked { Haptics.tick() } else { Haptics.liked() }
                taste.set(vote == .liked ? nil : .liked, for: m)
            }
            row("hand.thumbsdown", "לא בשבילי") { leave { withAnimation { taste.set(.disliked, for: m) } } }
            if let drop { row("xmark", "הסרה מהשורה") { leave { withAnimation { drop() } } } }
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .presentationDetents([.height(drop == nil ? 372 : 424)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(white: 0.15))
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
    }

    /// The sheet is down before anything else comes up.
    private func leave(_ then: @escaping () -> Void) {
        Haptics.tick()
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 380_000_000)
            then()
        }
    }

    private func row(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.system(size: 21)).frame(width: 30)
                Text(name).font(.system(size: 17, weight: .medium))
                Spacer(minLength: 0)
            }
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The two looks, drawn small, to choose from in the settings.
struct GoOnLooks: View {
    @AppStorage(GoOnLook.key) private var look = GoOnLook.wide

    var body: some View { HStack(spacing: 12) { ForEach(GoOnLook.allCases) { l in card(l) } }.padding(.vertical, 6) }

    private func card(_ l: GoOnLook) -> some View {
        Button { Haptics.tick(); withAnimation(.easeOut(duration: 0.2)) { look = l } } label: {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 7) {
                    if l == .wide { ForEach(0..<2, id: \.self) { wide($0) } } else { ForEach(0..<3, id: \.self) { poster($0) } }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 104)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(look == l ? 1 : 0.12), lineWidth: look == l ? 2 : 0.7))
                Text(l.name).font(.system(size: 14, weight: look == l ? .semibold : .regular)).foregroundStyle(.white.opacity(look == l ? 1 : 0.6))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(look == l ? .isSelected : [])
    }

    private func tint(_ i: Int) -> LinearGradient {
        let c = [Color(red: 0.55, green: 0.2, blue: 0.22), Color(red: 0.2, green: 0.32, blue: 0.52), Color(red: 0.45, green: 0.34, blue: 0.16)][i]
        return LinearGradient(colors: [c, c.opacity(0.45)], startPoint: .top, endPoint: .bottom)
    }
    private func wide(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            RoundedRectangle(cornerRadius: 6).fill(tint(i)).frame(width: 64, height: 38)
                .overlay(alignment: .bottom) { Capsule().fill(.white.opacity(0.8)).frame(width: 50, height: 2).padding(.bottom, 5) }
            Capsule().fill(.white.opacity(0.5)).frame(width: 40, height: 4)
            Capsule().fill(.white.opacity(0.25)).frame(width: 26, height: 3)
        }
    }
    private func poster(_ i: Int) -> some View {
        VStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 5).fill(tint(i)).frame(width: 40, height: 54)
                .overlay { Image(systemName: "play.fill").font(.system(size: 7)).foregroundStyle(.white).frame(width: 18, height: 18).background(Circle().fill(.black.opacity(0.5))).overlay(Circle().strokeBorder(.white, lineWidth: 0.7)) }
            Capsule().fill(.white.opacity(0.3)).frame(width: 34, height: 2)
                .overlay(alignment: .leading) { Capsule().fill(Color(red: 0.87, green: 0.16, blue: 0.16)).frame(width: [22, 10, 28][i], height: 2) }
                .environment(\.layoutDirection, .leftToRight)
            HStack(spacing: 9) {
                Image(systemName: "info.circle")
                Image(systemName: "ellipsis").rotationEffect(.degrees(90))
            }
            .font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).frame(height: 13)
        }
        .frame(width: 40)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color(white: 0.12)))
    }
}
