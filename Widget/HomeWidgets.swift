import SwiftUI
import UIKit
import WidgetKit

struct BoardEntry: TimelineEntry {
    let date: Date
    let board: Board
    var turn = 0                    // which of the leaders are on show
}

struct BoardProvider: TimelineProvider {
    func placeholder(in context: Context) -> BoardEntry { BoardEntry(date: Date(), board: Board()) }
    func getSnapshot(in context: Context, completion: @escaping (BoardEntry) -> Void) { completion(BoardEntry(date: Date(), board: .load())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<BoardEntry>) -> Void) {
        let board = Board.load(), now = Date(), c = Calendar.current
        // "Tomorrow" becomes "today" at midnight, and the leaders change along the day.
        let nights = (1...3).compactMap { c.date(byAdding: .day, value: $0, to: c.startOfDay(for: now)) }
        let turns = (1...3).map { now.addingTimeInterval(Double($0) * 5 * 3600) }
        let entries = ([now] + nights + turns).sorted().map { BoardEntry(date: $0, board: board, turn: Int($0.timeIntervalSince(now) / (5 * 3600))) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

private func picture(_ names: [String]) -> UIImage? {
    for n in names { if let u = Board.file(n), let i = UIImage(contentsOfFile: u.path) { return i } }
    return nil
}

/// A picture that fills its place, melting into the dark at its foot.
private struct Scene: View {
    let title: Board.Title
    var tall = false
    var shade = true
    var body: some View {
        Color(white: 0.11)
            .overlay {
                if let i = picture(tall ? [title.tall] : [title.wide, title.tall]) {
                    Image(uiImage: i).resizable().widgetAccentedRenderingMode(.fullColor).aspectRatio(contentMode: .fill)
                } else {
                    Text(title.title).font(.caption.weight(.semibold)).multilineTextAlignment(.center).padding(6)
                }
            }
            .overlay {
                if shade {
                    LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: .black.opacity(0.35), location: 0.55), .init(color: .black.opacity(0.88), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .clipped()
    }
}

private struct Nothing: View {
    let icon: String, text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title2)
            Text(text).font(.caption).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.7))
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension View {
    func popcorn() -> some View {
        environment(\.layoutDirection, .rightToLeft).foregroundStyle(.white).containerBackground(for: .widget) { Color(white: 0.09) }
    }
}

/// Two in a row, one or two rows, edge to edge.
private struct Tiles<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let rows: Int
    @ViewBuilder let tile: (Item) -> Tile
    var body: some View {
        VStack(spacing: 2) {
            ForEach(0..<rows, id: \.self) { r in
                let part = Array(items.dropFirst(r * 2).prefix(2))
                if !part.isEmpty { HStack(spacing: 2) { ForEach(part) { tile($0) } } }
            }
        }
    }
}

// MARK: - going on

struct GoingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Board.goingKind, provider: BoardProvider()) { GoingBoard(entry: $0).popcorn() }
            .configurationDisplayName("המשך צפייה")
            .description("ממשיכים בלחיצה מאיפה שעצרת.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

private struct GoingBoard: View {
    @Environment(\.widgetFamily) private var family
    let entry: BoardEntry

    var body: some View {
        let list = entry.board.going
        if let first = list.first {
            if family == .systemSmall {
                tile(first).widgetURL(first.play)
            } else {
                Tiles(items: Array(list.prefix(family == .systemLarge ? 4 : 2)), rows: family == .systemLarge ? 2 : 1) { g in Link(destination: g.play) { tile(g) } }
            }
        } else { Nothing(icon: "play.circle", text: "מה שתתחיל לראות\nיחכה לך כאן") }
    }

    private func tile(_ g: Board.Going) -> some View {
        Scene(title: g.title)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.title.title).font(.system(size: 15, weight: .bold)).lineLimit(2).minimumScaleFactor(0.8)
                    Text(g.line).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.8)).lineLimit(1).minimumScaleFactor(0.8)
                    if g.share > 0 {
                        GeometryReader { p in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.3))
                                Capsule().fill(.white).frame(width: max(3, p.size.width * min(1, g.share)))
                            }
                        }
                        .frame(height: 3)
                        .environment(\.layoutDirection, .leftToRight)       // as the film's own bar
                        .padding(.top, 4)
                    }
                }
                .padding(14)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(g.title.title), \(g.line)")
    }
}

// MARK: - tonight

struct TonightWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Board.tonightKind, provider: BoardProvider()) { TonightBoard(entry: $0).popcorn() }
            .configurationDisplayName("מה רואים הערב")
            .description("המובילים של היום, וחיפוש בלחיצה.")
            .supportedFamilies([.systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

private struct TonightBoard: View {
    @Environment(\.widgetFamily) private var family
    let entry: BoardEntry

    var body: some View {
        let all = entry.board.tonight, n = family == .systemLarge ? 6 : 3
        if all.count < n { Nothing(icon: "popcorn", text: "פתח את פופקורן פעם אחת\nוההמלצות יופיעו כאן") } else {
            let pages = all.count / n, from = (entry.turn % pages) * n, list = Array(all[from..<from + n])
            if family == .systemLarge {
                VStack(spacing: 10) {
                    row(Array(list.prefix(3)))
                    row(Array(list.suffix(3)))
                    Link(destination: URL(string: "popcorntv://search")!) {
                        Label("חיפוש", systemImage: "magnifyingglass").font(.system(size: 15, weight: .semibold)).foregroundStyle(.black)
                            .frame(maxWidth: .infinity).frame(height: 40).background(Capsule().fill(.white))
                    }
                }
                .padding(12)
            } else {
                HStack(spacing: 10) {
                    row(list)
                    Link(destination: URL(string: "popcorntv://search")!) {
                        Image(systemName: "magnifyingglass").font(.system(size: 19, weight: .semibold)).foregroundStyle(.black)
                            .frame(width: 46).frame(maxHeight: .infinity).background(Capsule().fill(.white))
                    }
                    .accessibilityLabel("חיפוש")
                }
                .padding(12)
            }
        }
    }

    private func row(_ list: [Board.Title]) -> some View {
        HStack(spacing: 10) {
            ForEach(list) { t in
                Link(destination: t.page) { Scene(title: t, tall: true, shade: false).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                    .accessibilityLabel(t.title)
            }
        }
    }
}

// MARK: - soon

struct SoonWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Board.soonKind, provider: BoardProvider()) { SoonBoard(entry: $0).popcorn() }
            .configurationDisplayName("בקרוב בשבילך")
            .description("הפרקים הבאים של הסדרות שלך, וסרטים ששמרת ומגיעים לבית.")
            .supportedFamilies([.systemSmall, .systemMedium])
            .contentMarginsDisabled()
    }
}

private struct SoonBoard: View {
    @Environment(\.widgetFamily) private var family
    let entry: BoardEntry

    var body: some View {
        let list = entry.board.soon.filter { (Board.days(to: $0.day, from: entry.date) ?? -1) >= 0 }
        if let first = list.first {
            if family == .systemSmall {
                tile(first).widgetURL(first.title.page)
            } else {
                Tiles(items: Array(list.prefix(2)), rows: 1) { s in Link(destination: s.title.page) { tile(s) } }
            }
        } else { Nothing(icon: "calendar", text: "אין כרגע תאריכים קרובים\nלסדרות ולסרטים שלך") }
    }

    private func tile(_ s: Board.Soon) -> some View {
        let day = Board.words(s.day, from: entry.date)
        return Scene(title: s.title)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(day).font(.system(size: 20, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7)
                    Text(s.title.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Text(s.what).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                }
                .padding(14)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(s.title.title), \(s.what), \(day)")
    }
}

// MARK: - the lock screen

struct RingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Board.ringKind, provider: BoardProvider()) { e in
            let g = e.board.going.first
            Gauge(value: min(1, max(0, g?.share ?? 0))) { EmptyView() } currentValueLabel: {
                if let g, g.share > 0 { Text("\(Int(g.share * 100))%").font(.system(size: 14, weight: .bold)) } else { Image(systemName: g == nil ? "popcorn.fill" : "play.fill") }
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetURL(g?.play)
            .accessibilityLabel(g.map { "להמשיך את \($0.title.title)" } ?? "פופקורן")
            .containerBackground(for: .widget) { AccessoryWidgetBackground() }
        }
        .configurationDisplayName("להמשיך לראות")
        .description("כמה ראית ממה שהתחלת. לחיצה ממשיכה אותו.")
        .supportedFamilies([.accessoryCircular])
    }
}
