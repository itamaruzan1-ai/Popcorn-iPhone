import Foundation

/// When every line inside the video begins, for the whole film, without playing it. An MKV file has an index, and most of the programs that
/// make such files write every subtitle in it. So it is enough to read its beginning and the index: a megabyte or two out of many thousands.
enum Timeline {
    struct Reference: Sendable { let language: String; let starts: [Double] }
    typealias Fetch = @Sendable (_ from: Int, _ length: Int) async -> Data?

    static func load(_ url: URL, headers: [String: String]) async -> [Reference] {
        await read { from, length in
            var r = URLRequest(url: url, timeoutInterval: 20)
            headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
            r.setValue("bytes=\(from)-\(from + length - 1)", forHTTPHeaderField: "Range")
            // 206: only the part that was asked for. Anything else would be the whole film.
            guard let (stream, answer) = try? await URLSession.shared.bytes(for: r), (answer as? HTTPURLResponse)?.statusCode == 206 else { return nil }
            var d = Data()
            d.reserveCapacity(length)
            do { for try await b in stream { d.append(b); if d.count >= length { break } } } catch { return nil }
            return d
        }
    }

    private struct Element { let id: Int; let from: Int; let length: Int; var end: Int { from + length } }

    private static func element(_ d: [UInt8], _ at: Int) -> Element? {
        guard at < d.count, d[at] != 0 else { return nil }
        let a = d[at].leadingZeroBitCount + 1
        guard a <= 4, at + a < d.count else { return nil }
        let id = d[at..<(at + a)].reduce(0) { $0 << 8 | Int($1) }, s = at + a
        guard d[s] != 0 else { return nil }
        let b = d[s].leadingZeroBitCount + 1
        guard s + b <= d.count else { return nil }
        var size = Int(d[s]) & ((1 << (8 - b)) - 1), open = size == (1 << (8 - b)) - 1
        for x in d[(s + 1)..<(s + b)] { size = size << 8 | Int(x); if x != 0xFF { open = false } }
        return Element(id: id, from: s + b, length: open ? Int(Int32.max) * 1024 : size)
    }
    private static func inside(_ d: [UInt8], _ e: Element) -> [Element] {
        var at = e.from, out: [Element] = []
        while at < min(e.end, d.count), let x = element(d, at) { out.append(x); at = x.end }
        return out
    }
    private static func number(_ d: [UInt8], _ e: Element) -> Int { e.end <= d.count && e.length <= 8 ? d[e.from..<e.end].reduce(0) { $0 << 8 | Int($1) } : 0 }
    private static func words(_ d: [UInt8], _ e: Element) -> String { e.end <= d.count ? String(decoding: d[e.from..<e.end].filter { $0 != 0 }, as: UTF8.self) : "" }

    static func read(_ fetch: Fetch) async -> [Reference] {
        guard let first = await fetch(0, 192 * 1024) else { return [] }
        let head = [UInt8](first)
        guard let ebml = element(head, 0), ebml.id == 0x1A45DFA3, let film = element(head, ebml.end), film.id == 0x18538067 else { return [] }
        var places: [Int: Int] = [:], tracks: (d: [UInt8], e: Element)?, scale = 1_000_000.0
        /// One part of the file as a whole, from where the list says it is.
        func part(_ id: Int, most: Int) async -> (d: [UInt8], e: Element)? {
            guard let at = places[id], let start = await fetch(film.from + at, 64 * 1024).map({ [UInt8]($0) }), let e = element(start, 0), e.id == id, e.length > 0, e.end <= most else { return nil }
            if e.end <= start.count { return (start, e) }
            guard let all = await fetch(film.from + at, e.end).map({ [UInt8]($0) }), all.count >= e.end else { return nil }
            return (all, e)
        }
        func list(_ d: [UInt8], _ e: Element) {
            for seek in inside(d, e) where seek.id == 0x4DBB {
                let p = inside(d, seek)
                if let i = p.first(where: { $0.id == 0x53AB }), let w = p.first(where: { $0.id == 0x53AC }) { places[number(d, i)] = places[number(d, i)] ?? number(d, w) }
            }
        }
        func unit(_ d: [UInt8], _ e: Element) { if let s = inside(d, e).first(where: { $0.id == 0x2AD7B1 }) { scale = Double(number(d, s)) } }
        var at = film.from
        while let e = element(head, at), e.id != 0x1F43B675 {
            places[e.id] = places[e.id] ?? at - film.from
            if e.end <= head.count {
                if e.id == 0x114D9B74 { list(head, e) }
                if e.id == 0x1549A966 { unit(head, e) }
                if e.id == 0x1654AE6B { tracks = (head, e) }
            }
            at = e.end
        }
        // Sometimes the first list only points to a second one, at the end of the file.
        if places[0x1C53BB6B] == nil, let more = await part(0x114D9B74, most: 1 << 20) { list(more.d, more.e) }
        if tracks == nil { tracks = await part(0x1654AE6B, most: 4 << 20) }
        guard let tracks else { return [] }
        var kinds: [Int: (language: String, pictures: Bool)] = [:]
        for t in inside(tracks.d, tracks.e) where t.id == 0xAE {
            var n = 0, type = 0, language = "eng", codec = ""
            for x in inside(tracks.d, t) {
                switch x.id {
                case 0xD7: n = number(tracks.d, x)
                case 0x83: type = number(tracks.d, x)
                case 0x22B59C: language = words(tracks.d, x)
                case 0x86: codec = words(tracks.d, x)
                default: break
                }
            }
            if type == 0x11 { kinds[n] = (Language.plain(language), !codec.hasPrefix("S_TEXT")) }
        }
        guard !kinds.isEmpty, let index = await part(0x1C53BB6B, most: 12 << 20) else { return [] }
        var starts: [Int: [Double]] = [:]
        for point in inside(index.d, index.e) where point.id == 0xBB {
            var time = 0.0
            for x in inside(index.d, point) {
                if x.id == 0xB3 { time = Double(number(index.d, x)) * scale / 1e9 }
                guard x.id == 0xB7, let t = inside(index.d, x).first(where: { $0.id == 0xF7 }) else { continue }
                let n = number(index.d, t)
                if kinds[n] != nil { starts[n, default: []].append(time) }
            }
        }
        return starts.compactMap { n, s in
            guard let k = kinds[n] else { return nil }
            var all = s.sorted()
            // Subtitles that are pictures are written twice, when they come and when they go.
            if k.pictures { all = stride(from: 0, to: all.count, by: 2).map { all[$0] } }
            return all.count >= 20 ? Reference(language: k.language, starts: all) : nil
        }.sorted { $0.starts.count > $1.starts.count }
    }
}
