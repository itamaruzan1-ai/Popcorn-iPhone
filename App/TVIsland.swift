import ActivityKit
import AVFoundation
import Darwin
import ImageIO
import UIKit

/// After a film was thrown to the TV, the phone turns into a small remote for it: in the Dynamic Island and on the lock screen,
/// without opening anything. The TV itself is asked now and then where it is.
@MainActor
final class TVIsland {
    static let shared = TVIsland()
    private typealias State = TVAttributes.ContentState

    private var activity: Activity<TVAttributes>?
    private var last: State?
    private var film: String?           // what it is about
    private var poster: Data?
    private var posterFile: String?
    private var logoFile: String?
    private var watch: Task<Void, Never>?
    private var silence: AVAudioPlayer?
    private var began = Date()

    var wanted: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Right when it is sent: later the app may no longer be on the screen, and iOS wouldn't let it begin.
    func begin(_ m: MediaMatch, _ e: Episode?, at: Double = 0) {
        end()
        sent = (at, Watched.shared.entries[m.id]?.spots[Watched.part(e)]?.length ?? 0)
        guard wanted, UIApplication.shared.applicationState != .background else { return }
        began = Date()
        film = m.id
        let s = State(title: String(m.title.prefix(80)), subtitle: Self.line(e) ?? m.year, waiting: true, playing: true, start: Date(), end: Date(), left: 0, progress: 0, series: e != nil)
        guard let a = try? Activity.request(attributes: TVAttributes(), content: ActivityContent(state: s, staleDate: nil)) else { return }
        activity = a
        last = s
        picture(m)
        quiet(true)
        follow()
    }

    /// The app was opened, and the TV plays something that wasn't sent from here.
    func notice(_ m: MediaMatch, _ e: Episode?, at: Double) {
        if let a = activity, a.activityState == .active || a.activityState == .stale { return }
        adopt()
        guard activity == nil, UIApplication.shared.applicationState == .active, PlayerCenter.shared.request == nil, refused != m.id else { return }
        begin(m, e, at: at)
    }
    private var refused: String?        // swiped away by hand: not again for the same film

    /// One that is left from before the app was closed: is it still true?
    func adopt() {
        guard activity == nil, let a = Activity<TVAttributes>.activities.first(where: { $0.activityState == .active }) else { return }
        activity = a
        last = a.content.state
        poster = last?.poster
        posterFile = last?.posterFile
        logoFile = last?.logoFile
        began = .distantPast
        follow()
    }

    func end() {
        watch?.cancel()
        watch = nil
        activity = nil
        last = nil
        film = nil
        poster = nil
        posterFile = nil
        logoFile = nil
        quiet(false)
        for a in Activity<TVAttributes>.activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    func press(_ a: TVAct) async {
        adopt()
        // The button turns at once; the TV's own answer comes right after.
        if var s = last, a == .play || a == .pause {
            let now = Date()
            if a == .pause, s.playing { s.left = max(0, Int(s.end.timeIntervalSince(now))); s.progress = Self.part(s, now) }
            if a == .play, !s.playing {
                let whole = s.end.timeIntervalSince(s.start)
                s.end = now.addingTimeInterval(Double(s.left))
                s.start = s.end.addingTimeInterval(-whole)
            }
            s.playing = a == .play
            await put(s)
        }
        if case .on(let n) = await TVLink.shared.act(a.rawValue, island: true) { await show(n) }
    }

    /// Asks the TV. While it still looks for the film quite often, and then only now and then.
    private func follow() {
        watch?.cancel()
        watch = Task { [weak self] in
            var silent = 0
            while !Task.isCancelled {
                guard let self, self.activity != nil else { return }
                try? await Task.sleep(nanoseconds: self.last?.waiting == true ? 3_000_000_000 : 15_000_000_000)
                guard !Task.isCancelled else { return }
                if let s = self.activity?.activityState, s == .dismissed || s == .ended {
                    self.refused = s == .dismissed ? self.film : nil
                    return self.end()
                }
                self.quiet(true)
                switch await TVLink.shared.act("", island: true) {
                case .on(let n):
                    silent = 0
                    await self.show(n)
                case .nothing:
                    // It takes a moment until the TV opens the film.
                    if Date().timeIntervalSince(self.began) > 60 { return self.end() }
                case .silent:
                    // A weak Wi-Fi is no reason to leave: what is known goes on by its own clock.
                    silent += 1
                    if silent == 3 { await self.guess() }
                    if silent > (self.last?.waiting == true ? 40 : 60) { return self.end() }
                }
            }
        }
    }

    /// The TV said that it plays, and since then nothing is heard. From how it was sent it is known about where it is.
    private func guess() async {
        guard var s = last, s.waiting, sent.length > 0 else { return }
        let start = began.addingTimeInterval(8 - sent.at)
        s.waiting = false
        s.start = start
        s.end = start.addingTimeInterval(sent.length)
        s.left = max(0, Int(s.end.timeIntervalSinceNow))
        s.progress = Self.part(s, Date())
        await put(s)
    }
    private var sent: (at: Double, length: Double) = (0, 0)

    private func show(_ n: TVLink.Playing) async {
        guard activity != nil else { return }
        // Another film was chosen on the TV itself.
        if n.match.id != film { film = n.match.id; poster = nil; posterFile = nil; logoFile = nil; picture(n.match) }
        guard n.on, n.length > 0 else { return }
        let now = Date(), left = max(0, n.length - n.at), end = now.addingTimeInterval(left)
        var s = State(title: String(n.match.title.prefix(80)), subtitle: Self.line(n.episode) ?? n.match.year, playing: !n.paused, start: end.addingTimeInterval(-n.length), end: end,
                      left: Int(left), progress: n.at / n.length, poster: poster, more: n.more, series: n.episode != nil, posterFile: posterFile, logoFile: logoFile)
        if let l = last, !l.waiting, l.title == s.title, l.subtitle == s.subtitle, l.playing == s.playing, l.poster == s.poster, l.posterFile == s.posterFile, l.logoFile == s.logoFile, l.more == s.more {
            // It runs on its own. Only a jump is worth an update.
            if s.playing ? abs(l.end.timeIntervalSince(s.end)) < 5 : abs(l.left - s.left) < 5 { return }
        }
        if let l = last, !l.waiting, l.playing, s.playing, abs(l.end.timeIntervalSince(s.end)) < 5 { s.end = l.end; s.start = l.start }
        await put(s)
    }
    private func put(_ s: State) async {
        last = s
        await activity?.update(ActivityContent(state: s, staleDate: s.waiting ? nil : s.end.addingTimeInterval(s.playing ? 300 : 3 * 3600)))
    }
    private static func part(_ s: State, _ now: Date) -> Double {
        let whole = s.end.timeIntervalSince(s.start)
        return whole > 0 ? min(1, max(0, now.timeIntervalSince(s.start) / whole)) : 0
    }
    private static func line(_ e: Episode?) -> String? { e.map { String([$0.label, $0.name].compactMap { $0 }.joined(separator: " · ").prefix(80)) } }

    /// Silence that mixes with any other sound: with it iOS lets the app go on asking the TV while something else is on the screen.
    private func quiet(_ on: Bool) {
        guard on, PlayerCenter.shared.request == nil else {
            silence?.stop()
            silence = nil
            return
        }
        // Closing a film here ends every sound of the app, this one too.
        if let s = silence, s.isPlaying { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        silence = try? AVAudioPlayer(data: Self.nothing)
        silence?.numberOfLoops = -1
        silence?.volume = 0
        silence?.play()
    }
    /// The app leaves the screen.
    func away() { if activity != nil { quiet(true) } }

    /// One second of silence.
    private static let nothing: Data = {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + 16000)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(8000); u32(16000); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(16000)
        d.append(Data(count: 16000))
        return d
    }()

    /// The poster, tiny inside the update and sharp through the shared folder, and the title as its own logo.
    private func picture(_ m: MediaMatch) {
        let id = m.id
        if let url = m.poster {
            Task {
                guard let i = await patiently(id, { await Pictures.shared.load(url) }) else { return }
                let d = await Task.detached { Self.packed(i, limit: 2300) }.value
                let name = Self.share("tvisland-", id, ".jpg", Self.sized(i, 200).jpegData(compressionQuality: 0.8))
                guard film == id, var s = last else { return }
                poster = d
                posterFile = name
                s.poster = d
                s.posterFile = name
                await put(s)
            }
        }
        Task {
            guard let i = await patiently(id, { await TitleLogo.image(for: m) }), i.size.width > 0, i.size.height > 0 else { return }
            // At most 190 by 48 points, in the island's three pixels per point.
            let k = min(190 / i.size.width, 48 / i.size.height)
            let size = CGSize(width: (i.size.width * k).rounded(.up), height: (i.size.height * k).rounded(.up))
            let f = UIGraphicsImageRendererFormat()
            f.scale = 3
            f.opaque = false
            let png = UIGraphicsImageRenderer(size: size, format: f).pngData { _ in i.draw(in: CGRect(origin: .zero, size: size)) }
            guard let name = Self.share("tvlogo-", id, ".png", png), film == id, var s = last else { return }
            logoFile = name
            s.logoFile = name
            await put(s)
        }
    }
    /// The network may be away for a moment. Once more, and again, as long as it is the same title.
    private func patiently(_ id: String, _ load: () async -> UIImage?) async -> UIImage? {
        for wait in [0, 4, 15, 45] as [UInt64] {
            if wait > 0 { try? await Task.sleep(nanoseconds: wait * 1_000_000_000) }
            guard film == id else { return nil }
            if let i = await load() { return film == id ? i : nil }
        }
        return nil
    }
    /// Into the folder that the widget reads too, in place of the one before.
    private static func share(_ kind: String, _ id: String, _ end: String, _ data: Data?) -> String? {
        let name = kind + id.replacingOccurrences(of: ":", with: "-") + end
        guard let data, let file = TVAttributes.file(name), (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        let dir = file.deletingLastPathComponent()
        for old in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where old.hasPrefix(kind) && old != name {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(old))
        }
        return name
    }

    /// The largest picture that fits in the few bytes an update may carry. JPEG, although HEIC needs half of it: the island
    /// can't always open HEIC, and then it is black.
    nonisolated private static func packed(_ i: UIImage, limit: Int) -> Data? {
        for width in [174, 150, 130, 112, 96, 80, 66, 54] as [CGFloat] {
            guard let cg = sized(i, width).cgImage else { continue }
            for q in [0.55, 0.42, 0.3] {
                let d = NSMutableData()
                guard let to = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { continue }
                CGImageDestinationAddImage(to, cg, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
                if CGImageDestinationFinalize(to), d.length <= limit { return d as Data }
            }
        }
        return nil
    }

    nonisolated private static func sized(_ i: UIImage, _ width: CGFloat) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        let size = CGSize(width: width, height: width * 1.5)
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in i.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// The last number of this phone's address in the home network, the same in every app on it. By it the remote and Popcorn know
/// through the TV that they are on one phone, and only one of them shows the island.
enum HomeNumber {
    static var mine: Int? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let i = next?.pointee {
            next = i.ifa_next
            guard let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), String(cString: i.ifa_name) == "en0" else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return Int(ip & 255)
        }
        return nil
    }
}
