import ActivityKit
import AVFoundation
import ImageIO
import MediaPlayer
import UIKit

/// After a film was thrown to the TV, the phone turns into a small remote for it: in the Dynamic Island and on the lock screen,
/// without opening anything. The TV itself is asked now and then where it is. An iPad has no island: there it is the film's card in Control Center.
@MainActor
final class TVIsland {
    static let shared = TVIsland()
    private typealias State = TVAttributes.ContentState

    private var activity: Activity<TVAttributes>?
    private var last: State?
    private var film: String?           // what it is about
    private var poster: Data?
    private var watch: Task<Void, Never>?
    private var silence: AVAudioPlayer?
    private var began = Date()
    private var card: TVCard?
    private var pausedAt: Date?
    private var live: Bool { activity != nil || card != nil }

    var wanted: Bool { Pad.on || ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Right when it is sent: later the app may no longer be on the screen, and iOS wouldn't let it begin.
    func begin(_ m: MediaMatch, _ e: Episode?) {
        end()
        guard wanted, UIApplication.shared.applicationState != .background else { return }
        began = Date()
        film = m.id
        let s = State(title: String(m.title.prefix(80)), subtitle: Self.line(e), waiting: true, playing: true, start: Date(), end: Date(), left: 0, progress: 0)
        if Pad.on { card = TVCard() } else {
            guard let a = try? Activity.request(attributes: TVAttributes(), content: ActivityContent(state: s, staleDate: nil)) else { return }
            activity = a
        }
        last = s
        card?.show(s)
        picture(m)
        follow()
    }

    /// The iPad was opened while the TV plays. Music that is heard here is not stopped for that.
    func seen(_ m: MediaMatch, _ e: Episode?) {
        guard Pad.on, !live, PlayerCenter.shared.request == nil, !AVAudioSession.sharedInstance().isOtherAudioPlaying else { return }
        begin(m, e)
    }
    /// A film begins here, and the card is now its own.
    func step() { card?.leave() }

    /// One that is left from before the app was closed: is it still true?
    func adopt() {
        guard !Pad.on else { return }
        guard activity == nil, let a = Activity<TVAttributes>.activities.first(where: { $0.activityState == .active }) else { return }
        activity = a
        last = a.content.state
        poster = last?.poster
        began = .distantPast
        follow()
    }

    func end() {
        watch?.cancel()
        watch = nil
        activity = nil
        card?.leave()
        card = nil
        pausedAt = nil
        last = nil
        film = nil
        poster = nil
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
        if case .on(let n) = await TVLink.shared.act(a.rawValue) { await show(n) }
    }
    func turn() async { await press(last?.playing == true ? .pause : .play) }
    /// Dragged on the bar of the card.
    func seek(_ t: Double) async {
        if var s = last, !s.waiting {
            let whole = s.end.timeIntervalSince(s.start)
            s.start = Date().addingTimeInterval(-t)
            s.end = s.start.addingTimeInterval(whole)
            s.left = Int(max(0, whole - t))
            s.progress = whole > 0 ? min(1, t / whole) : 0
            await put(s)
        }
        _ = await TVLink.shared.act("seek:\(Int(t))")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if case .on(let n) = await TVLink.shared.act("") { await show(n) }
    }

    /// Asks the TV. While it still looks for the film quite often, and then only now and then.
    private func follow() {
        watch?.cancel()
        watch = Task { [weak self] in
            var silent = 0
            while !Task.isCancelled {
                guard let self, self.live else { return }
                try? await Task.sleep(nanoseconds: self.last?.waiting == true ? 3_000_000_000 : 15_000_000_000)
                guard !Task.isCancelled else { return }
                if self.card == nil { self.quiet(UIApplication.shared.applicationState == .background) }
                if let p = self.pausedAt, self.card != nil, Date().timeIntervalSince(p) > 900 { return self.end() }     // nobody watches any more
                switch await TVLink.shared.act("") {
                case .on(let n):
                    silent = 0
                    await self.show(n)
                case .nothing:
                    // It takes a moment until the TV opens the film.
                    if Date().timeIntervalSince(self.began) > 25 { return self.end() }
                case .silent:
                    silent += 1
                    if silent > 8 { return self.end() }
                }
            }
        }
    }

    private func show(_ n: TVLink.Playing) async {
        guard live else { return }
        // Another film was chosen on the TV itself.
        if n.match.id != film { film = n.match.id; poster = nil; card?.art = nil; picture(n.match) }
        guard n.on, n.length > 0 else { return }
        let now = Date(), left = max(0, n.length - n.at), end = now.addingTimeInterval(left)
        var s = State(title: String(n.match.title.prefix(80)), subtitle: Self.line(n.episode), playing: !n.paused, start: end.addingTimeInterval(-n.length), end: end,
                      left: Int(left), progress: n.at / n.length, poster: poster, more: n.more)
        if card == nil, let l = last, !l.waiting, l.title == s.title, l.subtitle == s.subtitle, l.playing == s.playing, l.poster == s.poster, l.more == s.more {
            // It runs on its own. Only a jump is worth an update.
            if s.playing ? abs(l.end.timeIntervalSince(s.end)) < 5 : abs(l.left - s.left) < 5 { return }
        }
        if let l = last, !l.waiting, l.playing, s.playing, abs(l.end.timeIntervalSince(s.end)) < 5 { s.end = l.end; s.start = l.start }
        await put(s)
    }
    private func put(_ s: State) async {
        last = s
        pausedAt = s.playing ? nil : pausedAt ?? Date()
        card?.show(s)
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
        guard silence == nil else { return }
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
    fileprivate static let nothing: Data = {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + 16000)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(8000); u32(16000); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(16000)
        d.append(Data(count: 16000))
        return d
    }()

    private func picture(_ m: MediaMatch) {
        guard let url = m.poster else { return }
        Task {
            guard let i = await Pictures.shared.load(url) else { return }
            if let card {
                guard film == m.id, let s = last else { return }
                card.art = TVCard.artwork(i)
                return card.show(s)
            }
            let d = await Task.detached { Self.packed(i, limit: 2300) }.value
            guard film == m.id, var s = last else { return }
            poster = d
            s.poster = d
            await put(s)
        }
    }

    /// The largest picture that fits in the few bytes an update may carry. HEIC needs about half of what JPEG does.
    nonisolated private static func packed(_ i: UIImage, limit: Int) -> Data? {
        for width in [174, 150, 130, 112, 96, 80, 66, 54] as [CGFloat] {
            guard let cg = sized(i, width).cgImage else { continue }
            for q in [0.55, 0.42, 0.3] {
                for type in ["public.heic", "public.jpeg"] {
                    let d = NSMutableData()
                    guard let to = CGImageDestinationCreateWithData(d, type as CFString, 1, nil) else { continue }
                    CGImageDestinationAddImage(to, cg, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
                    if CGImageDestinationFinalize(to), d.length <= limit { return d as Data }
                }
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

/// The film of the TV as "now playing" of the iPad: in Control Center and on the lock screen, with the picture, the time and the keys.
/// iOS gives that place only to whoever makes a sound that doesn't mix with others, so a silent one is played.
@MainActor
final class TVCard {
    var art: MPMediaItemArtwork?
    private var silence: AVAudioPlayer?
    private var held = false

    /// Asked for away from the main thread.
    nonisolated static func artwork(_ p: UIImage) -> MPMediaItemArtwork { MPMediaItemArtwork(boundsSize: p.size) { _ in p } }

    func show(_ s: TVAttributes.ContentState) {
        guard PlayerCenter.shared.request == nil else { return }        // the player here has a card of its own
        if !held {
            held = true
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? AVAudioSession.sharedInstance().setActive(true)
            silence = try? AVAudioPlayer(data: TVIsland.nothing)
            silence?.numberOfLoops = -1
            silence?.volume = 0
            keys()
        }
        // The key on the card shows what the sound really does, not what is written.
        if s.playing { silence?.play() } else { silence?.pause() }
        var i: [String: Any] = [MPMediaItemPropertyTitle: s.title, MPMediaItemPropertyArtist: s.waiting ? "נפתח בטלוויזיה…" : s.subtitle ?? "מתנגן בטלוויזיה",
                                MPNowPlayingInfoPropertyPlaybackRate: s.playing && !s.waiting ? 1.0 : 0.0]
        let whole = s.end.timeIntervalSince(s.start)
        if !s.waiting, whole > 0 {
            i[MPMediaItemPropertyPlaybackDuration] = whole
            i[MPNowPlayingInfoPropertyElapsedPlaybackTime] = s.playing ? Date().timeIntervalSince(s.start) : whole - Double(s.left)
        }
        if let art { i[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = i
    }

    func leave() {
        guard held else { return }
        held = false
        silence?.stop()
        silence = nil
        let c = MPRemoteCommandCenter.shared()
        for x in [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.skipForwardCommand, c.skipBackwardCommand, c.changePlaybackPositionCommand] { x.removeTarget(nil) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func keys() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { _ in Self.run { await TVIsland.shared.press(.play) } }
        c.pauseCommand.addTarget { _ in Self.run { await TVIsland.shared.press(.pause) } }
        c.togglePlayPauseCommand.addTarget { _ in Self.run { await TVIsland.shared.turn() } }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipForwardCommand.addTarget { _ in Self.run { await TVIsland.shared.press(.forward) } }
        c.skipBackwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.addTarget { _ in Self.run { await TVIsland.shared.press(.back) } }
        c.changePlaybackPositionCommand.addTarget { e in
            guard let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            return Self.run { await TVIsland.shared.seek(t) }
        }
    }
    /// While it is paused the app may be asleep; this gives it the seconds it needs.
    nonisolated private static func run(_ what: @escaping @MainActor @Sendable () async -> Void) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor in
            let time = UIApplication.shared.beginBackgroundTask(withName: "card")
            await what()
            UIApplication.shared.endBackgroundTask(time)
        }
        return .success
    }
}
