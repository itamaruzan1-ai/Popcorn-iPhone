import UIKit
import WidgetKit

/// Writes the board of the widgets: what to go on with, the leaders of today, and what is coming.
@MainActor
final class WidgetFeed {
    static let shared = WidgetFeed()
    private var board = Board.load()
    private var busy = false, again = false

    /// When the app opens, and when it leaves the screen.
    func update() async {
        guard Board.file("x") != nil else { return }        // signed without a folder to share
        if busy {
            // Whoever holds the app awake for this waits for its end.
            again = true
            while busy { try? await Task.sleep(nanoseconds: 150_000_000); if Task.isCancelled { return } }
            return
        }
        busy = true
        defer { busy = false }
        repeat {
            again = false
            let before = board
            board.going = await going()
            board.soon = Ahead.shared.items.filter { ($0.day.flatMap { Board.days(to: $0, from: Date()) } ?? -1) >= 0 }.prefix(6)
                .map { .init(title: title($0.match), day: $0.day ?? "", what: $0.what) }
            for t in board.going.map(\.title) + board.soon.map(\.title) { await wide(t) }
            write(before)
            await tonight()
        } while again
        clean()
    }

    private func title(_ m: MediaMatch) -> Board.Title { .init(title: m.title, type: m.type, tmdb: m.tmdb ?? 0, year: m.year, poster: m.poster) }

    private func going() async -> [Board.Going] {
        let all = (Taste.shared.resume(.movie) + Taste.shared.resume(.series)).map(\.match)
            .compactMap { m in Watched.shared.entries[m.id].map { (m, $0.last) } }.sorted { $0.1 > $1.1 }
        var out: [Board.Going] = []
        for (m, _) in all where out.count < 4 {
            var e: Episode?
            if m.type == "series" {
                e = await GoOn.episode(m)
                if e == nil { continue }
            }
            if GoOn.finished(m, e) { continue }             // nothing after it yet
            let s = Watched.shared.spot(m, e) > 0 ? GoOn.spot(m, e) : nil
            if s == nil, m.type != "series" { continue }
            out.append(.init(title: title(m), season: e?.season, episode: e?.number, share: s?.share ?? 0, left: s.map { max(1, Int((($0.length - $0.at) / 60).rounded())) } ?? 0))
        }
        return out
    }

    private func tonight() async {
        guard board.tonight.count < 6 || Date().timeIntervalSince(board.tonightDate ?? .distantPast) > 6 * 3600 else { return }
        let before = board
        let films = await Taste.shared.tonight(.movie), series = await Taste.shared.tonight(.series)
        var out: [Board.Title] = []
        for i in 0..<max(films.count, series.count) where out.count < 12 {
            for m in [films, series].compactMap({ i < $0.count ? $0[i] : nil }) where out.count < 12 {
                let t = title(m)
                if t.tmdb > 0, let u = m.poster, await store(u, t.tall, CGSize(width: 300, height: 450)) { out.append(t) }
            }
        }
        guard out.count >= 6 else { return }
        board.tonight = out
        board.tonightDate = Date()
        write(before)
    }

    // MARK: files

    private func write(_ before: Board) {
        board.save()
        func tell(_ kind: String, _ same: Bool) { if !same { WidgetCenter.shared.reloadTimelines(ofKind: kind) } }
        tell(Board.goingKind, before.going == board.going)
        tell(Board.ringKind, before.going.first == board.going.first)
        tell(Board.soonKind, before.soon == board.soon)
        tell(Board.tonightKind, before.tonight == board.tonight)
    }

    private func wide(_ t: Board.Title) async {
        if let f = Board.file(t.wide), FileManager.default.fileExists(atPath: f.path) { return }
        var u = Backdrops.shared.url(t.id)
        if u == nil { u = await Novelty.shared.ask(MediaMatch(title: t.title, year: t.year, type: t.type, tmdb: t.tmdb, imdb: nil, poster: t.poster, overview: nil))?.backdrop }
        if let u, await store(u, t.wide, CGSize(width: 720, height: 405)) { return }
        if let p = t.poster { _ = await store(p, t.tall, CGSize(width: 300, height: 450)) }
    }

    private func store(_ url: URL, _ name: String, _ size: CGSize) async -> Bool {
        guard let file = Board.file(name) else { return false }
        if FileManager.default.fileExists(atPath: file.path) { return true }
        guard let i = await Pictures.shared.load(url), i.size.width > 0, i.size.height > 0 else { return false }
        return await Task.detached {
            let f = UIGraphicsImageRendererFormat()
            f.scale = 1
            f.opaque = true
            let k = max(size.width / i.size.width, size.height / i.size.height), w = i.size.width * k, h = i.size.height * k
            let small = UIGraphicsImageRenderer(size: size, format: f).image { _ in i.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)) }
            return (try? small.jpegData(compressionQuality: 0.82)?.write(to: file, options: .atomic)) != nil
        }.value
    }

    private func clean() {
        guard let dir = Board.file("x")?.deletingLastPathComponent() else { return }
        let keep = Set((board.tonight + board.going.map(\.title) + board.soon.map(\.title)).flatMap { [$0.tall, $0.wide] })
        for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasPrefix("pop-") && !keep.contains(n) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(n))
        }
    }
}
