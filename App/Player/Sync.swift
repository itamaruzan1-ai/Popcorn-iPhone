import Foundation

/// Puts a subtitle file in time by the subtitles that are inside the video, in whatever language: those are always right,
/// and people speak at the same moments in every translation.
enum Sync {
    /// `starts`: when lines inside the video began. Returns how much later the file has to be, or nil when it isn't clear.
    static func delay(_ starts: [Double], _ cues: [Cue]) -> Double? {
        guard starts.count >= 6, let low = starts.min(), let high = starts.max() else { return nil }
        let reach = 90.0, step = 0.1
        let near = cues.filter { $0.from > low - reach - 1 && $0.from < high + reach + 1 }.map(\.from)
        guard near.count >= 6 else { return nil }
        var votes = [Int](repeating: 0, count: Int(2 * reach / step) + 3)
        for s in starts {
            var mine = Set<Int>()               // one line gives one vote to a place
            for c in near where abs(s - c) <= reach { mine.insert(Int(((s - c + reach) / step).rounded())) }
            for i in mine { votes[i] += 1 }
        }
        func sum(_ i: Int) -> Int { (max(0, i - 2)...min(votes.count - 1, i + 2)).reduce(0) { $0 + votes[$1] } }
        guard let best = votes.indices.max(by: { sum($0) < sum($1) }) else { return nil }
        let about = Double(best) * step - reach
        // The very middle of the lines that agree.
        let off = starts.compactMap { s in near.map { s - $0 }.min { abs($0 - about) < abs($1 - about) } }.filter { abs($0 - about) <= 0.35 }.sorted()
        guard off.count >= 5, Double(off.count) >= Double(starts.count) * 0.6 else { return nil }
        // Another place that is nearly as good means that it was luck.
        let rival = votes.indices.filter { abs($0 - best) > 8 }.map(sum).max() ?? 0
        guard Double(rival) <= Double(sum(best)) * 0.75 else { return nil }
        return off[off.count / 2]
    }
}

extension Sync {
    struct Fit: Sendable {
        let cues: [Cue]
        let share: Double           // how many of the lines begin together with one inside the video
        let order: [Int]            // which line of the file each of them is
        let shift: Double           // how far they were moved, in the middle of the film
    }

    /// The whole file against the whole film. It may have been made for another speed (25 pictures a second instead of 23.976),
    /// and for a version with something more or less in it, so every stretch of the film is asked for itself.
    static func fit(_ cues: [Cue], to all: [Timeline.Reference]) -> Fit? {
        var best: Fit?
        for r in all.prefix(6) {
            for speed in [1, 25 / 23.976, 23.976 / 25, 24 / 23.976, 23.976 / 24, 25.0 / 24, 24.0 / 25] {
                guard let f = fit(cues, r.starts, speed) else { continue }
                if f.share > (best?.share ?? 0) + 0.03 { best = f }
                if f.share > 0.85 { return f }
            }
        }
        return best.flatMap { $0.share >= 0.5 ? $0 : nil }
    }

    private static func fit(_ cues: [Cue], _ starts: [Double], _ speed: Double) -> Fit? {
        let run = speed == 1 ? cues : cues.map { Cue(from: $0.from * speed, to: $0.to * speed, text: $0.text, top: $0.top) }
        var places: [(at: Double, by: Double)] = [], asked = 0
        for a in stride(from: 0, to: max(1, starts.count - 12), by: 12) {
            let part = Array(starts[a..<min(starts.count, a + 24)])
            guard part.count >= 12 else { continue }
            asked += 1
            if let d = delay(part, run) { places.append((part[part.count / 2], d)) }
        }
        guard asked > 0, places.count >= 2 || asked < 3, Double(places.count) >= Double(asked) * 0.4 else { return nil }
        // One stretch that says something else than both its neighbours is mistaken.
        let sure = places.indices.filter { i in
            let near = [i - 1, i + 1].filter(places.indices.contains)
            return near.isEmpty || near.contains { abs(places[$0].by - places[i].by) < 0.8 }
        }.map { places[$0] }
        guard !sure.isEmpty else { return nil }
        func by(_ t: Double) -> Double {
            // Between two stretches that nearly agree it moves over slowly; a real cut is a step.
            guard let r = sure.firstIndex(where: { $0.at - $0.by >= t }), r > 0 else { return t <= sure[0].at - sure[0].by ? sure[0].by : sure[sure.count - 1].by }
            let a = sure[r - 1], b = sure[r], p = (t - a.at + a.by) / max(0.01, b.at - b.by - a.at + a.by)
            return abs(a.by - b.by) < 0.5 ? a.by + (b.by - a.by) * min(1, max(0, p)) : p < 0.5 ? a.by : b.by
        }
        let placed = run.enumerated().map { i, c -> (i: Int, c: Cue) in let d = by(c.from); return (i, Cue(from: max(0, c.from + d), to: max(0.1, c.to + d), text: c.text, top: c.top)) }
            .sorted { ($0.c.from, $0.i) < ($1.c.from, $1.i) }
        let out = placed.map(\.c)
        var i = 0, hit = 0
        for c in out {
            while i + 1 < starts.count, abs(starts[i + 1] - c.from) <= abs(starts[i] - c.from) { i += 1 }
            if abs(starts[i] - c.from) <= 0.4 { hit += 1 }
        }
        return Fit(cues: out, share: Double(hit) / Double(max(1, min(out.count, starts.count))), order: placed.map(\.i), shift: sure[sure.count / 2].by)
    }
}
