import SwiftUI

/// Pictures for episodes that have none in any library, as in most Israeli series: one frame of the episode itself, taken here and kept on the device.
/// One episode at a time, only those that are on the screen, only on Wi-Fi, and never while something plays.
@MainActor
final class Stills: ObservableObject {
    static let shared = Stills()

    struct Wish { let key: String, match: MediaMatch, episode: Episode }
    @Published private(set) var made: [String: UIImage] = [:]
    @Published private(set) var scenes: [Int: [URL]] = [:]          // of the series, until the frame is here
    private var wishes: [Wish] = []
    private var work: Task<Void, Never>?
    private var tried: [String: Date] = [:]
    private var asking = Set<Int>()
    private var names: [Int: [String]] = [:]
    private var roots: [String: [String]] = [:]

    static func key(_ m: MediaMatch, _ e: Episode) -> String { "\(m.tmdb.map(String.init) ?? m.imdb ?? m.id)-\(e.season)-\(e.number)" }

    private static let folder: URL = {
        var u = URL.applicationSupportDirectory.appending(path: "stills", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        return u
    }()
    private static func file(_ key: String) -> URL { folder.appending(path: key.filter { $0.isLetter || $0.isNumber || $0 == "-" } + ".jpg") }

    func want(_ m: MediaMatch, _ e: Episode) {
        let key = Self.key(m, e)
        guard made[key] == nil else { return }
        if let d = try? Data(contentsOf: Self.file(key)), let i = UIImage(data: d) {
            if made.count > 200 { made = [:] }
            made[key] = i
            return
        }
        backdrops(m)
        guard e.aired, !wishes.contains(where: { $0.key == key }), tried[key].map({ Date().timeIntervalSince($0) > 1800 }) ?? true else { return }
        wishes.append(Wish(key: key, match: m, episode: e))
        go()
    }
    /// It went off the screen.
    func leave(_ m: MediaMatch, _ e: Episode) {
        let key = Self.key(m, e)
        wishes.removeAll { $0.key == key }
    }

    private func backdrops(_ m: MediaMatch) {
        guard let id = m.tmdb, scenes[id] == nil, asking.insert(id).inserted else { return }
        Task {
            defer { asking.remove(id) }
            guard let d = await TMDB.get("/tv/\(id)/images?include_image_language=null,he,en") else { return }
            let all = (d["backdrops"] as? [[String: Any]] ?? []).filter { $0["iso_639_1"] is NSNull || $0["iso_639_1"] == nil }
            scenes[id] = all.prefix(12).compactMap { ($0["file_path"] as? String).flatMap { URL(string: "https://image.tmdb.org/t/p/w300\($0)") } }
        }
    }

    private var may: Bool { !NetState.shared.mobile && PlayerCenter.shared.request == nil }

    private func go() {
        guard work == nil else { return }
        work = Task {
            defer { work = nil }
            // Whoever only passes over the list asks for nothing.
            try? await Task.sleep(nanoseconds: 700_000_000)
            while !wishes.isEmpty, may {
                let w = wishes.removeFirst()
                tried[w.key] = Date()
                if let i = await frame(w) {
                    if made.count > 200 { made = [:] }
                    withAnimation(.easeOut(duration: 0.3)) { made[w.key] = i }
                    if let d = i.jpegData(compressionQuality: 0.8) { try? d.write(to: Self.file(w.key), options: .atomic) }
                } else if !may { tried[w.key] = nil }           // a film began: not the episode's fault
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            if !may { wishes = [] }
        }
    }

    private func frame(_ w: Wish) async -> UIImage? {
        guard let ids = await self.ids(w) else { return nil }
        let e = w.episode, called = await self.called(w.match)
        var all: [Source] = []
        await AddonStore.shared.sources(type: "series", ids: ids) { a in
            all += a.sources.map { s in
                var s = s
                s.verdict = Naming.check(s.file, names: called, year: w.match.year.flatMap { Int($0.prefix(4)) }, season: e.season, episode: e.number)
                return s
            }
        }
        // A frame of another episode is worse than none. Of the right ones the lightest is enough.
        let good = all.filter { $0.verdict == .right && !$0.facts.slow && !$0.facts.fake }.sorted { ($0.bytes ?? .max) < ($1.bytes ?? .max) }
        for s in good.prefix(2) where may {
            if let i = await Frame.take(s, Double(e.minutes.flatMap { $0 > 3 ? $0 : nil } ?? 24) * 60, go: { self.may }) { return i }
        }
        return nil
    }

    private func ids(_ w: Wish) async -> [String]? {
        let tail = ":\(w.episode.season):\(w.episode.number)"
        if let r = roots[w.match.id] { return r.map { $0 + tail } }
        var imdb = w.match.imdb
        if imdb == nil, let id = w.match.tmdb {
            guard let d = await TMDB.get("/tv/\(id)/external_ids") else { return nil }
            imdb = d["imdb_id"] as? String
        }
        let r = [imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }, w.match.tmdb.map { "tmdb:\($0)" }].compactMap { $0 }
        guard !r.isEmpty else { return nil }
        roots[w.match.id] = r
        return r.map { $0 + tail }
    }
    private func called(_ m: MediaMatch) async -> [String] {
        guard let id = m.tmdb else { return [m.title] }
        if let n = names[id] { return n }
        guard let d = await TMDB.get("/tv/\(id)?language=en-US") else { return [m.title] }
        let n = [m.title] + ["name", "original_name"].compactMap { d[$0] as? String }
        names[id] = n
        return n
    }
}

/// Opens a file for a moment, jumps in, and takes one picture that isn't black.
@MainActor
private final class Frame {
    private var last: UIImage?

    static func take(_ s: Source, _ length: Double, go: () -> Bool) async -> UIImage? {
        let f = Frame()
        let peek = Peek(s.url.absoluteString, s.headers) { _, picture in
            Task { @MainActor in f.last = UIImage(cgImage: picture) }
        }
        defer { peek.stop() }
        // After the opening, and early enough to give nothing away.
        for (n, part) in [0.15, 0.22, 0.3].enumerated() {
            f.last = nil
            peek.look(length * part)
            for _ in 0..<(n == 0 ? 80 : 40) where f.last == nil {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard go(), !Task.isCancelled else { return nil }
            }
            guard f.last != nil else { return nil }
            // The first may still be of the moment before the jump.
            try? await Task.sleep(nanoseconds: 900_000_000)
            if let i = f.last, clear(i) { return i }
        }
        return nil
    }

    /// Enough light, and enough difference in it: no black, no title on one color.
    private static func clear(_ i: UIImage) -> Bool {
        guard let cg = i.cgImage else { return false }
        let w = 32, h = 18
        var p = [UInt8](repeating: 0, count: w * h)
        let drawn = p.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return false }
        let mean = p.reduce(0.0) { $0 + Double($1) } / Double(p.count), spread = (p.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / Double(p.count)).squareRoot()
        return mean > 28 && spread > 14
    }
}

/// In the place of a missing picture.
struct OwnStill: View {
    let match: MediaMatch
    let episode: Episode
    var numbered = true
    @ObservedObject private var stills = Stills.shared

    var body: some View {
        ZStack {
            if let i = stills.made[Stills.key(match, episode)] {
                Color.clear.overlay { Image(uiImage: i).resizable().aspectRatio(contentMode: .fill) }.clipped().transition(.opacity)
            } else {
                // The series itself, darkened, and the number of the episode.
                if let all = match.tmdb.flatMap({ stills.scenes[$0] }), !all.isEmpty { Poster(url: all[(episode.season * 5 + episode.number) % all.count]) }
                LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                if numbered {
                    Text("\(episode.number)").font(.system(size: 24, weight: .heavy, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 9).padding(.bottom, 5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear { stills.want(match, episode) }
        .onDisappear { stills.leave(match, episode) }
    }
}
