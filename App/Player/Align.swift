import Foundation

/// Where a stretch of one film's sound lies in another copy of it. The voices differ, one speaks Hebrew, but the music and the noises are the same:
/// so the two are laid over each other at every place, and where they are the same film one place stands out far above all others.
enum Align {
    static let rate = 8000.0

    struct Place { let at: Double, sure: Double }

    /// `small` and `large` are stereo, left and right in turn. Tells how many seconds into the large one the small one begins, and how much that place stands out.
    static func find(_ small: [Int16], in large: [Int16]) -> Place? {
        let a = small.count / 2, b = large.count / 2
        guard a > Int(rate) * 4, b > a + 200 else { return nil }
        var best: Place?
        // What differs between left and right is mostly music, without the voices, which stand in the middle.
        for side in [true, false] {
            guard let x = channel(small, side), let y = channel(large, side), let p = place(x, y) else { continue }
            if p.sure > best?.sure ?? 0 { best = p }
        }
        return best
    }

    private static func channel(_ s: [Int16], _ side: Bool) -> [Float]? {
        let n = s.count / 2
        var out = [Float](repeating: 0, count: n), sum = 0.0
        for i in 0..<n {
            let l = Float(s[2 * i]), r = Float(s[2 * i + 1])
            out[i] = side ? l - r : l + r
            sum += Double(out[i])
        }
        let middle = Float(sum / Double(n))
        var power = 0.0
        for i in 0..<n { out[i] -= middle; power += Double(out[i] * out[i]) }
        // Silent, or a mono sound that has nothing at the sides.
        return power / Double(n) > 9 ? out : nil
    }

    private static func place(_ a: [Float], _ b: [Float]) -> Place? {
        var n = 1
        while n < b.count + 1 { n *= 2 }
        // Both in one go: one as the real part and the other as the imaginary one.
        var re = [Float](repeating: 0, count: n), im = re
        let w = 2 * Float.pi / Float(a.count - 1)
        for i in 0..<a.count { re[i] = a[i] * (0.5 - 0.5 * cos(w * Float(i))) }
        for i in 0..<b.count { im[i] = b[i] }
        turn(&re, &im, back: false)
        var cr = [Float](repeating: 0, count: n), ci = cr, most: Float = 0
        let low = Int(120 / rate * Double(n)), high = Int(3200 / rate * Double(n))
        for k in low...high {
            let m = n - k
            let ar = (re[k] + re[m]) / 2, ai = (im[k] - im[m]) / 2, br = (im[k] + im[m]) / 2, bi = (re[m] - re[k]) / 2
            // B times the mirror of A.
            cr[k] = br * ar + bi * ai
            ci[k] = bi * ar - br * ai
            most = max(most, (cr[k] * cr[k] + ci[k] * ci[k]).squareRoot())
        }
        guard most > 0 else { return nil }
        // Every pitch says about as much as another, so that one loud tone doesn't decide.
        let floor = 1e-3 * pow(most, 0.8)
        for k in low...high {
            let size = (cr[k] * cr[k] + ci[k] * ci[k]).squareRoot(), g = 1 / (pow(size, 0.8) + floor)
            cr[k] *= g
            ci[k] *= g
            cr[n - k] = cr[k]
            ci[n - k] = -ci[k]
        }
        turn(&cr, &ci, back: true)
        let last = b.count - a.count
        var top = 0
        for i in 0...last where cr[i] > cr[top] { top = i }
        var second: Float = 0
        for i in 0...last where abs(i - top) > 80 && cr[i] > second { second = cr[i] }
        guard cr[top] > 0, second > 0 else { return nil }
        return Place(at: Double(top) / rate, sure: Double(cr[top] / second))
    }

    /// The Fourier transform, in place; the count is a power of two.
    private static func turn(_ re: inout [Float], _ im: inout [Float], back: Bool) {
        let n = re.count
        re.withUnsafeMutableBufferPointer { re in
            im.withUnsafeMutableBufferPointer { im in
                var j = 0
                for i in 1..<n {
                    var bit = n >> 1
                    while j & bit != 0 { j ^= bit; bit >>= 1 }
                    j ^= bit
                    if i < j { re.swapAt(i, j); im.swapAt(i, j) }
                }
                let half = n / 2
                var wr = [Float](repeating: 0, count: half), wi = wr
                for k in 0..<half {
                    let t = 2 * Double.pi * Double(k) / Double(n) * (back ? 1 : -1)
                    wr[k] = Float(cos(t))
                    wi[k] = Float(sin(t))
                }
                wr.withUnsafeBufferPointer { wr in
                    wi.withUnsafeBufferPointer { wi in
                        var size = 2
                        while size <= n {
                            let h = size / 2, step = n / size
                            var i = 0
                            while i < n {
                                var w = 0
                                for k in i..<(i + h) {
                                    let xr = re[k + h] * wr[w] - im[k + h] * wi[w], xi = re[k + h] * wi[w] + im[k + h] * wr[w]
                                    re[k + h] = re[k] - xr
                                    im[k + h] = im[k] - xi
                                    re[k] += xr
                                    im[k] += xi
                                    w += step
                                }
                                i += size
                            }
                            size *= 2
                        }
                    }
                }
            }
        }
    }
}

/// Finds out whether two files are the very same cut of a film, and how far apart they begin.
struct Match {
    /// Hears a stretch of a file: from where, how long. Left and right in turn; empty when it didn't work.
    typealias Ear = (Double, Double) async -> [Int16]

    /// How much later the dubbed file says everything, in seconds; nothing when it isn't the same cut all along.
    /// `length`: of the dubbed one. `points`: how many places are compared.
    static func offset(film: Ear, dub: Ear, length: Double, points: Int = 5, long: Double = 12, note: (String) -> Void = { _ in }) async -> Double? {
        guard length > 600 else { return nil }
        var found: [Double] = [], missed = 0
        for i in 0..<points {
            if Task.isCancelled { return nil }
            let at = (length * (0.07 + 0.8 * Double(i) / Double(points - 1))).rounded()
            let guess = found.last, reach = guess == nil ? 50.0 : 2.0
            async let one = film(at, long)
            let from = max(0, at + (guess ?? 0) - reach)
            let b = await dub(from, long + 2 * reach), a = await one
            guard let p = Align.find(a, in: b), p.sure > 2.2 else {
                note("\(at): nothing")
                missed += 1
                // A quiet place, or another cut. One of these is forgiven.
                if missed > 1 { return nil }
                continue
            }
            let o = from + p.at - at
            note(String(format: "%.0f: %.4f sure %.1f", at, o, p.sure))
            if let g = guess, abs(o - g) > 0.04 { return nil }
            found.append(o)
        }
        guard found.count >= points - 1, let low = found.min(), let high = found.max(), high - low < 0.06 else { return nil }
        return found.sorted()[found.count / 2]
    }
}
