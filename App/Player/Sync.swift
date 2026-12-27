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
