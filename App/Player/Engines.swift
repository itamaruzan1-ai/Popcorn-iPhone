import AVFoundation
import AVKit
import UIKit
import Libmpv

struct Track: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case audio, subtitle }
    let id: String
    let kind: Kind
    let language: String
    let name: String
    var on: Bool
    var codec = ""              // as mpv calls it, with its profile
    var channels = 0

    /// Not the film's own sound: someone talks over it.
    var extra: Bool { name.range(of: "comment|descri|director|isolated", options: [.regularExpression, .caseInsensitive]) != nil }
    /// Only the signs, or only what is said in other languages.
    var partial: Bool { kind == .subtitle && name.range(of: "forced|signs|songs|כפוי", options: [.regularExpression, .caseInsensitive]) != nil }
    /// The name that is printed on the box, only by what is known about it.
    var format: String {
        let c = codec.lowercased(), all = c + " " + name.lowercased()
        let kind: String? = all.contains("atmos") ? "Dolby Atmos" : c.hasPrefix("truehd") || c.hasPrefix("mlp") ? "Dolby TrueHD" : c.hasPrefix("eac3") ? "Dolby Digital Plus" : c.hasPrefix("ac3") ? "Dolby Digital"
            : c.hasPrefix("dts") || c.hasPrefix("dca") ? (all.contains("dts:x") || all.contains("dts-x") ? "DTS:X" : all.range(of: "hd[ -]?ma|master", options: .regularExpression) != nil ? "DTS-HD MA" : "DTS")
            : c.hasPrefix("aac") ? "AAC" : c.hasPrefix("flac") ? "FLAC" : c.hasPrefix("opus") ? "Opus" : c.hasPrefix("pcm") ? "PCM" : c.hasPrefix("mp3") ? "MP3" : nil
        let wide = [1: "מונו", 2: "סטריאו", 6: "5.1", 7: "6.1", 8: "7.1"][channels]
        return [kind, wide].compactMap { $0 }.joined(separator: " · ")
    }
    /// The better sound: more of the room first, and then how little was thrown away.
    var worth: Int {
        let f = format, order = ["DTS:X", "Dolby TrueHD", "DTS-HD MA", "FLAC", "PCM", "Dolby Atmos", "DTS", "Dolby Digital Plus", "Dolby Digital", "Opus", "AAC", "MP3"]
        return channels * 20 + (codec.lowercased().hasPrefix("truehd") && f.contains("Atmos") ? 15 : order.firstIndex { f.hasPrefix($0) }.map { 13 - $0 } ?? 0)
    }
}

enum EngineEvent: Sendable {
    case ready(length: Double)
    case time(Double)
    case speed(Double)              // how fast it comes, bytes a second, while more is still wanted
    case filling(Int)               // of what it waits for, in percent
    case slow(Double)               // it ran out of film; how fast it was coming, bytes a second
    case buffered(Double)
    case waiting(Bool)
    case paused(Bool)
    case tracks([Track])
    case ended
    case said(String)               // the words of the track inside the video, right now; the page shows them like any others
    case line(Double)                   // a line inside the video began, in the track that only keeps the time
    case floating(Bool)
    case note(String)
    case failed(String)
}

/// What the player asks of an engine. There are two: Apple's for the files it knows, and mpv for all the rest.
@MainActor
protocol PlayerEngine: AnyObject {
    var view: UIView { get }
    var tell: ((EngineEvent) -> Void)? { get set }
    var floats: Bool { get }                    // has a floating window
    func land() -> Bool                         // the window comes back to the page; false: there was none
    func load(_ url: URL, headers: [String: String], at: Double)
    func play()
    func pause()
    func seek(_ t: Double)
    func speed(_ v: Double)
    func pick(_ t: Track?, kind: Track.Kind)
    func fill(_ on: Bool, whole: Bool)          // whole: also over the black that is part of the film itself
    func subtitles(_ s: SubtitleStyle, delay: Double)
    func float()
    func patient(_ seconds: Double)             // how much it collects, once it ran out, before it goes on
    func stop()
}

/// Many films are stored with black above and below, and filling the screen leaves that black in place. How much larger the picture has to be so that
/// nothing of it is seen.
enum Whole {
    /// The black of each side, in shares of the picture. Where it isn't known, a wide picture is taken for the usual wide film inside it.
    static func usual(_ size: CGSize) -> CGSize {
        let a = size.width / max(1, size.height)
        return a > 1.6 && a < 2 ? CGSize(width: 0, height: (1 - a / 2.39) / 2) : .zero
    }
    static func zoom(_ size: CGSize, black: CGSize, room: CGSize) -> CGFloat {
        guard size.width > 1, size.height > 1, room.width > 1, room.height > 1 else { return 1 }
        let k = max(room.width / size.width, room.height / size.height)
        let w = size.width * k * (1 - 2 * black.width), h = size.height * k * (1 - 2 * black.height)
        // A hair more, so that no soft edge of the black stays.
        let z = max(room.width / w, room.height / h)
        return z > 1.002 ? min(1.8, z * 1.006) : 1
    }
}

// MARK: - Apple

@MainActor
final class AppleEngine: NSObject, PlayerEngine {
    private final class Surface: UIView {
        let player = AVPlayerLayer()
        var zoom: () -> CGFloat = { 1 }
        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            layer.addSublayer(player)
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            let z = zoom()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            player.frame = bounds.insetBy(dx: -bounds.width * (z - 1) / 2, dy: -bounds.height * (z - 1) / 2)
            CATransaction.commit()
        }
    }
    private let surface = Surface()
    private let player = AVPlayer()
    private var watch: [NSKeyValueObservation] = []
    private var clock: Any?
    private var end: NSObjectProtocol?
    private var pip: AVPictureInPictureController?
    private var rate: Float = 1
    private var start = 0.0
    private var groups: [Track.Kind: AVMediaSelectionGroup] = [:]
    var view: UIView { surface }
    var tell: ((EngineEvent) -> Void)?
    var floats: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    /// The window of Apple's player can't take the add-ons' words along, so with them it doesn't open by itself.
    func alone(_ on: Bool) { pip?.canStartPictureInPictureAutomaticallyFromInline = on }

    override init() {
        super.init()
        surface.backgroundColor = .black
        surface.player.player = player
        surface.player.videoGravity = .resizeAspect
        surface.zoom = { [weak self] in
            guard let self, whole, let s = player.currentItem?.presentationSize else { return 1 }
            return Whole.zoom(s, black: Whole.usual(s), room: surface.bounds.size)
        }
        player.allowsExternalPlayback = true
        pip = AVPictureInPictureController(playerLayer: surface.player)
        pip?.canStartPictureInPictureAutomaticallyFromInline = true
    }

    func load(_ url: URL, headers: [String: String], at: Double) {
        clear()
        start = at
        let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        watch = [
            item.observe(\.status) { [weak self] i, _ in
                let status = i.status, text = i.error?.localizedDescription ?? "", length = i.duration.seconds
                Task { @MainActor in self?.changed(status, text, length) }
            },
            player.observe(\.timeControlStatus) { [weak self] p, _ in
                let s = p.timeControlStatus
                Task { @MainActor in
                    self?.tell?(.waiting(s == .waitingToPlayAtSpecifiedRate))
                    if s != .waitingToPlayAtSpecifiedRate { self?.tell?(.paused(s == .paused)) }
                }
            },
            item.observe(\.loadedTimeRanges) { [weak self] i, _ in
                let end = i.loadedTimeRanges.last.map { $0.timeRangeValue.end.seconds } ?? 0
                Task { @MainActor in self?.tell?(.buffered(end)) }
            },
        ]
        end = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tell?(.ended) }
        }
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            let now = t.seconds
            Task { @MainActor in self?.tell?(.time(now)) }
        }
        player.replaceCurrentItem(with: item)
        play()
    }

    private func changed(_ s: AVPlayerItem.Status, _ text: String, _ length: Double) {
        if s == .failed { tell?(.failed(text)) }
        guard s == .readyToPlay, let item = player.currentItem else { return }
        if start > 0 { seek(start); start = 0 }
        tell?(.ready(length: length.isFinite ? length : 0))
        Task {
            var out: [Track] = []
            for (kind, sort) in [(Track.Kind.audio, AVMediaCharacteristic.audible), (.subtitle, .legible)] {
                guard let g = try? await item.asset.loadMediaSelectionGroup(for: sort) else { continue }
                groups[kind] = g
                let now = item.currentMediaSelection.selectedMediaOption(in: g)
                out += g.options.enumerated().map { i, o in
                    Track(id: "\(i)", kind: kind, language: Language.code(o.locale?.language.languageCode?.identifier ?? ""), name: o.displayName, on: o == now)
                }
            }
            tell?(.tracks(out))
        }
    }

    func play() { player.playImmediately(atRate: rate) }
    func pause() { player.pause() }
    func seek(_ t: Double) {
        let near = CMTime(value: 1, timescale: 5)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: near, toleranceAfter: near)
    }
    func speed(_ v: Double) {
        rate = Float(v)
        if player.timeControlStatus != .paused { player.rate = rate }
    }
    func pick(_ t: Track?, kind: Track.Kind) {
        guard let g = groups[kind] else { return }
        let o = t.flatMap { Int($0.id) }.flatMap { g.options.indices.contains($0) ? g.options[$0] : nil }
        if o != nil || kind == .subtitle { player.currentItem?.select(o, in: g) }
    }
    private var whole = false
    func fill(_ on: Bool, whole: Bool) {
        self.whole = on && whole
        surface.player.videoGravity = on ? .resizeAspectFill : .resizeAspect
        surface.setNeedsLayout()
    }
    func subtitles(_ s: SubtitleStyle, delay: Double) {}
    func patient(_ s: Double) { player.currentItem?.preferredForwardBufferDuration = s > 5 ? s * 3 : 0 }
    func float() { if pip?.isPictureInPictureActive == true { pip?.stopPictureInPicture() } else { pip?.startPictureInPicture() } }
    func land() -> Bool {
        guard let pip, pip.isPictureInPictureActive else { return false }
        pip.stopPictureInPicture()
        return true
    }
    private func clear() {
        watch.forEach { $0.invalidate() }
        watch = []
        if let clock { player.removeTimeObserver(clock) }
        clock = nil
        if let end { NotificationCenter.default.removeObserver(end) }
        end = nil
        groups = [:]
    }
    func stop() {
        clear()
        tell = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

// MARK: - mpv

/// MoltenVK sometimes asks for a drawable of 1×1, which would stay so; and the extended range may only be switched on the main thread.
private final class VideoLayer: CAMetalLayer {
    /// How many pictures were drawn on the page. Asked from the main thread, counted by whoever draws.
    private let lock = NSLock()
    private var count = 0
    var drawn: Int { lock.withLock { count } }
    /// Until a picture of the new shape is drawn the last one stays, whole and in its own proportions. Vulkan asks for it to be stretched.
    override var contentsGravity: CALayerContentsGravity {
        get { super.contentsGravity }
        set { super.contentsGravity = .resizeAspect }
    }
    override func nextDrawable() -> CAMetalDrawable? {
        lock.withLock { count += 1 }
        return super.nextDrawable()
    }
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1 && newValue.height > 1 { super.drawableSize = newValue } }
    }
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread { super.wantsExtendedDynamicRangeContent = newValue } else {
                DispatchQueue.main.sync { super.wantsExtendedDynamicRangeContent = newValue }
            }
        }
    }
}

/// The part of mpv that works away from the main thread. Everything about the handle happens on one queue.
private final class MPVCore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "popcorn.mpv", qos: .userInitiated)
    private var mpv: OpaquePointer?
    private let layer: VideoLayer
    private let tell: @Sendable (EngineEvent) -> Void
    private var sent = -1.0
    private var loaded = false
    private var sizes = 0
    private var mended = false
    private var apart = false                   // the frames go to the floating window
    private let press: FramePress

    init(_ layer: VideoLayer, _ press: FramePress, tell: @escaping @Sendable (EngineEvent) -> Void) {
        self.layer = layer
        self.press = press
        self.tell = tell
        queue.async { self.begin() }
    }

    private func begin() {
        guard let m = mpv_create() else { return tell(.failed("mpv")) }
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(m, "wid", MPV_FORMAT_INT64, &wid)
        for (k, v) in [("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"), ("hwdec", "videotoolbox"), ("video-rotate", "no"),
                       ("target-colorspace-hint", "yes"), ("keep-open", "yes"), ("idle", "yes"), ("cache", "yes"), ("cache-pause-wait", "4"), ("demuxer-max-bytes", "200MiB"),
                       ("demuxer-max-back-bytes", "40MiB"), ("network-timeout", "25"), ("audio-fallback-to-null", "yes"), ("audio-exclusive", "yes"), ("sid", "no"),
                       ("sub-auto", "no"), ("sws-allow-zimg", "no"), ("sws-scaler", "bilinear"), ("secondary-sub-visibility", "no"), ("sub-ass-override", "force"), ("sub-ass-style-overrides", "Encoding=-1"), ("sub-font", "Rubik"), ("sub-fonts-dir", Bundle.main.bundlePath + "/Fonts"), ("load-scripts", "no"), ("config", "no")] {
            mpv_set_option_string(m, k, v)
        }
        guard mpv_initialize(m) >= 0 else {
            mpv_terminate_destroy(m)
            return tell(.failed("mpv"))
        }
        mpv = m
        for (n, f) in [("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("demuxer-cache-time", MPV_FORMAT_DOUBLE), ("pause", MPV_FORMAT_FLAG),
                       ("paused-for-cache", MPV_FORMAT_FLAG), ("seeking", MPV_FORMAT_FLAG), ("eof-reached", MPV_FORMAT_FLAG), ("track-list", MPV_FORMAT_NONE), ("secondary-sub-start", MPV_FORMAT_DOUBLE), ("sub-text", MPV_FORMAT_NONE), ("cache-speed", MPV_FORMAT_DOUBLE), ("cache-buffering-state", MPV_FORMAT_DOUBLE)] {
            mpv_observe_property(m, 0, n, f)
        }
        mpv_set_wakeup_callback(m, { ctx in
            guard let ctx else { return }
            Unmanaged<MPVCore>.fromOpaque(ctx).takeUnretainedValue().wake()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private func wake() { queue.async { self.read() } }

    /// `later`: it takes a while, and nothing should wait for it.
    func command(_ args: [String], later: Bool = false) {
        queue.async {
            guard let m = self.mpv else { return }
            var c: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
            c.append(nil)
            if later { mpv_command_async(m, 0, &c) } else { mpv_command(m, &c) }
            for p in c { free(UnsafeMutablePointer(mutating: p)) }
        }
    }
    func patient(_ s: Double) { set("cache-pause-wait", String(Int(s))) }
    func set(_ name: String, _ value: String) { queue.async { if let m = self.mpv { mpv_set_property_string(m, name, value) } } }

    func load(_ url: String, headers: [String: String], at: Double) {
        queue.async { self.loaded = false; self.sent = -1; self.plain() }
        command(["change-list", "http-header-fields", "clr", ""])
        for (k, v) in headers {
            let clean = "\(k): \(v)".replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            if k.lowercased() == "user-agent" { set("user-agent", v) } else { command(["change-list", "http-header-fields", "append", clean]) }
        }
        set("start", at > 1 ? "+\(Int(at))" : "none")
        set("pause", "no")
        command(["loadfile", url, "replace"])
    }

    private func text(_ m: OpaquePointer, _ name: String) -> String? {
        guard let c = mpv_get_property_string(m, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    private func tracks(_ m: OpaquePointer) -> [Track] {
        (0..<(Int(text(m, "track-list/count") ?? "") ?? 0)).compactMap { i in
            let p = "track-list/\(i)/"
            guard let sort = text(m, p + "type"), ["audio", "sub"].contains(sort), let id = text(m, p + "id") else { return nil }
            let language = Language.code(text(m, p + "lang") ?? "")
            return Track(id: id, kind: sort == "audio" ? .audio : .subtitle, language: language, name: text(m, p + "title") ?? "", on: text(m, p + "selected") == "yes" && text(m, p + "main-selection") != "1",        // the other one is only listened to
                         codec: [text(m, p + "codec"), text(m, p + "codec-profile")].compactMap { $0 }.joined(separator: " "), channels: Int(text(m, p + "demux-channel-count") ?? "") ?? 0)
        }
    }

    private func read() {
        while let m = mpv, let e = mpv_wait_event(m, 0)?.pointee, e.event_id != MPV_EVENT_NONE {
            switch e.event_id {
            case MPV_EVENT_FILE_LOADED:
                loaded = true
                mend()
                tell(.ready(length: Double(text(m, "duration") ?? "") ?? 0))
                tell(.tracks(tracks(m)))
                chosen(m)
            case MPV_EVENT_END_FILE:
                guard let end = e.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee else { break }
                if end.reason == MPV_END_FILE_REASON_ERROR { tell(.failed(String(cString: mpv_error_string(end.error)))) }
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let p = e.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { break }
                changed(m, String(cString: p.name), p)
            case MPV_EVENT_SHUTDOWN:
                mpv = nil
                mpv_set_wakeup_callback(m, nil, nil)
                mpv_terminate_destroy(m)
            default: break
            }
        }
    }

    /// mpv measures its words by the height of the screen, so on a phone that stands they were huge, and it doesn't put right the marks that many Hebrew
    /// files have on the wrong side. So it only reads them, and the page shows them. Pictures of words, and drawn ones of another language, stay with mpv.
    private func chosen(_ m: OpaquePointer) {
        let codec = text(m, "current-tracks/sub/codec"), here = codec != nil
        let pictures = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub", "arib_caption"].contains(codec ?? "")
        let drawn = ["ass", "ssa"].contains(codec ?? "") && !["he", "ar"].contains(Language.code(text(m, "current-tracks/sub/lang") ?? ""))
        let now = here && !pictures && !drawn
        guard now != written || pictures != painted else { return }
        written = now
        painted = pictures
        mpv_set_property_string(m, "sub-visibility", now ? "no" : "yes")
        tell(.said(now ? said(m) : ""))
        scale(m)
    }
    /// The words, and a sign before them when they ask to stand at the head of the picture.
    private func said(_ m: OpaquePointer) -> String {
        let s = text(m, "sub-text") ?? ""
        return !s.isEmpty && SubtitleFile.high(text(m, "sub-text/ass") ?? "") ? SubtitleFile.up + s : s
    }
    private var written = false, painted = false, size = 1.0, narrow = 1.0
    private func scale(_ m: OpaquePointer) { mpv_set_property_string(m, "sub-scale", String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), size * (painted || apart ? 1 : narrow))) }
    /// `narrow`: the width beside the height, where the screen stands.
    func scale(_ s: Double, narrow n: Double) { queue.async { self.size = s; self.narrow = min(1, n); if let m = self.mpv { self.scale(m) } } }

    private func changed(_ m: OpaquePointer, _ name: String, _ p: mpv_event_property) {
        let number = p.format == MPV_FORMAT_DOUBLE ? p.data?.assumingMemoryBound(to: Double.self).pointee : nil
        let flag = p.format == MPV_FORMAT_FLAG ? (p.data?.assumingMemoryBound(to: Int32.self).pointee ?? 0) != 0 : nil
        switch name {
        case "time-pos":
            // It comes with every frame; ten times a second is enough for the words and the bar.
            if let t = number, abs(t - sent) >= 0.1 { sent = t; tell(.time(t)) }
        case "secondary-sub-start": if let t = number { tell(.line(t)) }
        case "duration": if loaded, let d = number { tell(.ready(length: d)) }
        case "demuxer-cache-time": if let t = number { tell(.buffered(t)) }
        case "cache-speed": if let v = number, v > 0, text(m, "demuxer-cache-idle") != "yes" { tell(.speed(v)) }
        case "cache-buffering-state": if let v = number { tell(.filling(Int(v))) }
        case "pause": if let flag { tell(.paused(flag)) }
        case "paused-for-cache", "seeking":
            if let flag { tell(.waiting(flag)) }
            if flag == true, name == "paused-for-cache" { tell(.slow(Double(text(m, "cache-speed") ?? "") ?? 0)) }
        case "eof-reached": if flag == true { tell(.ended) }
        case "track-list": if loaded { tell(.tracks(tracks(m))); chosen(m) }
        case "sub-text": if written { tell(.said(said(m))) }
        default: break
        }
    }

    /// What turns the film's colors into ordinary ones. From here on the frames are like those of any film, also for the phone.
    private func plainColors(_ m: OpaquePointer, _ s: inout FramePress.Shape) -> String? {
        let f = FilmColors.small(profile: text(m, "current-tracks/video/dolby-vision-profile"), matrix: text(m, "video-params/colormatrix"),
                                 light: text(m, "video-params/gamma"), width: s.width, height: s.height)
        if f?.contains("lut3d") == true { s.pq = false; s.hlg = false }
        return f
    }

    /// Some files say they are Dolby Vision of profile 5, but the instructions that go with every picture are missing. Then nobody turns
    /// the colors back, and the whole film is green and purple. The table does it, in the graphics chip.
    private func mend(_ tries: Int = 8) {
        queue.asyncAfter(deadline: .now() + 0.25) {
            guard let m = self.mpv, self.loaded, !self.apart, !self.mended, self.text(m, "current-tracks/video/dolby-vision-profile") == "5" else { return }
            guard let matrix = self.text(m, "video-params/colormatrix") else { if tries > 0 { self.mend(tries - 1) }; return }
            guard matrix != "dolbyvision" else { return }
            self.mended = true
            mpv_set_property_string(m, "image-lut-type", "conversion")
            mpv_set_property_string(m, "image-lut", Bundle.main.bundlePath + "/Tables/dolby-full.cube")
            mpv_set_property_string(m, "vf", "format=gamma=pq:primaries=bt.2020")
        }
    }
    private func plain() {
        guard let m = mpv else { return }
        mended = false
        mpv_set_property_string(m, "vf", "")
        mpv_set_property_string(m, "image-lut", "")
    }

    /// Back in front of the owner. The picture may still have the shape of the screen from before, and while the film is paused nothing draws it again.
    func comeBack(_ width: Int) {
        queue.asyncAfter(deadline: .now() + 0.35) {
            self.resized(width)
            self.queue.asyncAfter(deadline: .now() + 0.5) {
                guard let m = self.mpv, self.text(m, "pause") == "yes" else { return }
                self.command(["seek", "0", "relative+exact"])
            }
        }
    }

    /// The shape of the picture, not larger than the floating window needs.
    func shape(_ then: @escaping @Sendable (Int, Int) -> Void) {
        queue.async {
            guard let m = self.mpv, let w = Double(self.text(m, "video-params/dw") ?? ""), let h = Double(self.text(m, "video-params/dh") ?? ""), w > 0, h > 0 else { return }
            let k = min(1, 960 / max(w, h))
            then(max(2, Int(w * k) / 2 * 2), max(2, Int(h * k) / 2 * 2))
        }
    }

    /// The same film, from the same place, through the other output.
    func frames(_ on: Bool, then: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            guard let m = self.mpv, on != self.apart else { return then(false) }
            if on {
                // At double speed there are twice as many pictures, and here the processor makes them: it couldn't keep up, and the film crawled.
                // Every second one is enough for the small window, and whatever is late is left out.
                let hurried = (Double(self.text(m, "speed") ?? "") ?? 1) > 1.2
                mpv_set_property_string(m, "framedrop", "decoder+vo")
                mpv_set_property_string(m, "vd-lavc-skipframe", hurried ? "nonref" : "default")
                var s = FramePress.Shape()
                if let w = Double(self.text(m, "video-params/dw") ?? ""), let h = Double(self.text(m, "video-params/dh") ?? ""), w > 0, h > 0 {
                    let k = min(1, (hurried ? 640 : 960) / max(w, h))
                    s.width = max(2, Int(w * k) / 2 * 2)
                    s.height = max(2, Int(h * k) / 2 * 2)
                }
                let light = self.text(m, "video-params/gamma")
                s.pq = light == "pq"
                s.hlg = light == "hlg"
                let filter = self.plainColors(m, &s)
                guard self.press.attach(m, s) else { return then(false) }
                self.apart = true
                mpv_set_property_string(m, "panscan", "0")
                mpv_set_property_string(m, "video-zoom", "0")
                mpv_set_property_string(m, "hwdec", "videotoolbox-copy")
                if let filter, mpv_set_property_string(m, "vf", filter) < 0 { mpv_set_property_string(m, "vf", "") }
                mpv_set_property_string(m, "vo", "libmpv")
                then(s.pq)
            } else {
                self.apart = false
                self.plain()
                mpv_set_property_string(m, "framedrop", "vo")
                mpv_set_property_string(m, "vd-lavc-skipframe", "default")
                mpv_set_property_string(m, "hwdec", "videotoolbox")
                mpv_set_property_string(m, "vo", "gpu-next")
                self.mend()
                then(false)
            }
        }
    }

    /// mpv for the iPhone reads the size of the screen only when the shape of the picture changes. After a turn it is given a shape
    /// a hair wider, and then its own again. If that didn't help, the picture is switched off and on.
    func resized(_ width: Int) {
        queue.async {
            self.sizes += 1
            let mine = self.sizes
            guard self.loaded, !self.apart, let m = self.mpv, let shape = Double(self.text(m, "video-params/aspect") ?? ""), shape > 0 else { return }
            mpv_set_property_string(m, "video-aspect-override", String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), shape * 1.003))
            self.queue.asyncAfter(deadline: .now() + 0.3) {
                guard let m = self.mpv else { return }
                mpv_set_property_string(m, "video-aspect-override", "no")
                self.queue.asyncAfter(deadline: .now() + 0.5) {
                    guard mine == self.sizes, !self.apart, let m = self.mpv, let now = Int(self.text(m, "osd-width") ?? ""), now > 0, abs(now - width) > 2 else { return }
                    mpv_set_property_string(m, "vid", "no")
                    mpv_set_property_string(m, "vid", "auto")
                }
            }
        }
    }

    /// The layer has to live until mpv let go of it, so this object, which holds it, stays until then.
    func quit() {
        queue.async {
            guard let m = self.mpv else { return }
            self.mpv = nil
            self.press.detach()
            mpv_set_wakeup_callback(m, nil, nil)
            mpv_terminate_destroy(m)
        }
    }
}

@MainActor
final class MPVEngine: PlayerEngine {
    private final class Surface: UIView {
        let video = VideoLayer()
        var over: CALayer?, mat: CALayer?
        var spot: (CGRect) -> CGRect = { $0 }
        func settle() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            over?.frame = spot(bounds)
            mat?.frame = bounds
            CATransaction.commit()
        }
        var resized: (CGSize) -> Void = { _ in }
        /// The last scene of the window, over everything, while the page gets its own picture back.
        let curtain = UIImageView()
        private var told = CGSize.zero
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            video.contentsScale = UIScreen.main.nativeScale
            video.framebufferOnly = true
            video.backgroundColor = UIColor.black.cgColor
            video.contentsGravity = .resizeAspect
            layer.addSublayer(video)
            curtain.backgroundColor = .black
            curtain.contentMode = .scaleAspectFit
            curtain.layer.zPosition = 2
            curtain.isHidden = true
            addSubview(curtain)
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.frame = bounds
            curtain.frame = bounds
            CATransaction.commit()
            settle()
            let k = video.contentsScale, size = CGSize(width: (bounds.width * k).rounded(), height: (bounds.height * k).rounded())
            guard size.width > 1, size.height > 1, size != told else { return }
            told = size
            video.drawableSize = size
            resized(size)
        }
    }
    private let surface = Surface(frame: UIScreen.main.bounds)
    private var core: MPVCore?
    var view: UIView { surface }
    var tell: ((EngineEvent) -> Void)?
    var floats: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    private let floater = Floater()
    private var style = SubtitleStyle(), delay = 0.0, filled = false, whole = false, bright = false
    private var blacks: [CGFloat] = [], zoom: CGFloat = 1
    private var now = (time: 0.0, length: 0.0, paused: false)
    private var primed = Date.distantPast, asked = Date.distantPast, checked = Date.distantPast
    private var away = false                    // the window was closed while the app was behind

    init() {
        core = MPVCore(surface.video, floater.press) { [weak self] e in Task { @MainActor in self?.heard(e) } }
        surface.resized = { [weak self] s in self?.core?.resized(Int(s.width)); self?.look(); self?.enlarge() }
        surface.over = floater.layer
        surface.mat = floater.mat
        surface.layer.addSublayer(floater.mat)
        surface.layer.addSublayer(floater.layer)
        surface.spot = { [weak self] room in self.map { $0.floater.spot(in: room, filled: $0.filled, zoom: $0.zoom) } ?? room }
        floater.shaped = { [weak self] in self?.surface.settle() }
        floater.state = { [weak self] in self?.now ?? (0, 0, true) }
        floater.play = { [weak self] on in if on { self?.play() } else { self?.pause() } }
        floater.jump = { [weak self] s in if let self { seek(max(0, now.time + s)) } }
        floater.started = { [weak self] in self?.tell?(.floating(true)) }
        floater.closing = { [weak self] in self?.closing() }
        floater.ended = { [weak self] in self?.landed() }
        floater.failed = { [weak self] in
            self?.landed()
            self?.tell?(.note("החלון הצף לא נפתח"))
        }
    }

    private func heard(_ e: EngineEvent) {
        switch e {
        case .time(let t):
            now.time = t
            // The bar of the window counts at ordinary speed by itself.
            if floater.open, pace != 1, Date().timeIntervalSince(told) > 3 { told = Date(); floater.refresh() }
            // Now and then again: after another source, or whatever emptied the layer.
            // At the very beginning the shape may not be known yet; then again in a moment, not in twenty seconds.
            if !floater.on, !floater.ready, Date().timeIntervalSince(primed) > 20, Date().timeIntervalSince(asked) > 0.5 {
                asked = Date()
                core?.shape { [weak self] w, h in
                    Task { @MainActor in
                        guard let self, !self.floater.on, !self.floater.ready else { return }
                        self.primed = Date()
                        self.floater.prime(w, h)
                    }
                }
            }
            if Date().timeIntervalSince(checked) > 1.5, UIApplication.shared.applicationState == .active {
                checked = Date()
                learn()
                enlarge()
                surface.settle()
                if floater.wake() { floater.retire(); tell?(.floating(false)); back() } else if primed != .distantPast { floater.check() }
            }
        case .ready(let l): now.length = l; floater.prepare(); floater.refresh()
        case .paused(let p): now.paused = p; floater.refresh()
        case .waiting(let on):
            // The change of the picture itself is no waiting for the network.
            held = on && covered
            if held { return }
        default: break
        }
        tell?(e)
    }

    func float() {
        if floater.on { return floater.stop() }
        surface.settle()
        floater.still(surface, filled: filled, zoom: zoom)
        floater.begin()
        small()
    }

    /// The app is about to be left, or it was only a look at the notifications.
    func leaving(_ on: Bool) {
        if on {
            if floater.wake() { tell?(.floating(false)) }
            guard !floater.on, !floater.ready, !now.paused, now.length > 0, floats else { return }
            surface.settle()
            floater.still(surface, filled: filled, zoom: zoom)
            floater.standBy()
            small()
        } else if floater.ready {
            floater.standDown()
            if !floater.open { back() }
        }
    }
    var standing: Bool { floater.ready }
    /// The film is really seen somewhere.
    var seen: Bool { floater.open }
    func land() -> Bool {
        guard floater.open else { return false }
        floater.stop()
        return true
    }

    private func small() {
        core?.frames(true) { [weak self] bright in
            Task { @MainActor in
                self?.bright = bright
                self?.look()
            }
        }
    }

    /// The window closed. The graphics chip may be used again only when the app is in front.
    private func landed() {
        tell?(.floating(false))
        if returning {
            returning = false
            // The last scene that was seen in the window, not the one from when it began to close: no step back in time.
            if covered, let i = floater.press.latest() { surface.curtain.image = UIImage(cgImage: i) }
            fill(filled, whole: whole)
            return look()
        }
        guard UIApplication.shared.applicationState != .background else {
            away = true
            pause()
            uncover()
            return
        }
        back()
    }

    private var returning = false, covered = false, held = false, cover = 0
    /// The window is about to close. While it flies back the page already gets its picture, so that nothing is missing when it lands.
    private func closing() {
        guard !covered, let i = floater.press.latest() else { return }
        covered = true
        cover += 1
        surface.settle()
        surface.curtain.contentMode = filled ? .scaleAspectFill : .scaleAspectFit
        surface.curtain.image = UIImage(cgImage: i)
        surface.curtain.alpha = 1
        surface.curtain.isHidden = false
        Task {
            // The graphics chip may be used only when the app isn't behind any more.
            for _ in 0..<30 {
                if UIApplication.shared.applicationState != .background {
                    if floater.on, !returning { returning = true; back() }
                    return
                }
                guard floater.on else { return }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
    }
    private func uncover() {
        guard covered else { return }
        covered = false
        let mine = cover
        if held { held = false; tell?(.waiting(true)) }
        UIView.animate(withDuration: 0.22) { self.surface.curtain.alpha = 0 } completion: { _ in
            guard mine == self.cover else { return }
            self.surface.curtain.isHidden = true
            self.surface.curtain.image = nil
        }
    }

    private func back() {
        away = false
        let before = surface.video.drawn
        bright = false
        core?.frames(false) { _ in }
        look()
        fill(filled, whole: whole)
        core?.comeBack(Int(surface.video.drawableSize.width))
        Task {
            // Until the page really has its picture again, and the window has landed.
            for n in 0..<75 {
                try? await Task.sleep(nanoseconds: 40_000_000)
                if !floater.on, n > (covered ? 8 : 17), surface.video.drawn - before >= (now.paused ? 2 : 4) { break }
            }
            if !floater.on && !floater.ready { floater.hide() }
            uncover()
        }
    }

    /// true: it goes on in its window, and nothing else is to be done.
    func behind(_ on: Bool) -> Bool {
        if floater.wake() {
            tell?(.floating(false))
            if on { away = true; pause() } else { back() }
            return true
        }
        if on { return floater.on }
        primed = .distantPast                   // what waited under the picture may be gone by now
        if floater.ready { leaving(false); return true }
        if away { back(); return true }
        if floater.on { floater.stop(); return true }
        return false
    }

    /// The sound to start with, so that another language isn't heard first.
    func prefer(_ language: String) {
        let long = language.isEmpty ? nil : Locale.LanguageCode(language).identifier(.alpha3)
        core?.set("alang", [language, long].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ","))
    }
    func words(_ s: String) { floater.press.say(s, size: style.pip ?? SubtitleStyle.usualPip, style: style) }
    /// A track inside the video that isn't shown, only listened to.
    func listen(_ t: Track?) { core?.set("secondary-sid", t?.id ?? "no") }

    /// mpv reads and shows this file by itself.
    func add(_ subtitle: URL) { core?.command(["sub-add", subtitle.absoluteString, "select"], later: true) }

    func load(_ url: URL, headers: [String: String], at: Double) { load(url, headers: headers, at: at, voice: nil) }
    /// `voice`: the sound of another file, and how much later than here it says everything.
    func load(_ url: URL, headers: [String: String], at: Double, voice: (url: URL, later: Double)?) {
        primed = .distantPast
        floater.press.forget()
        blacks = []
        core?.command(["change-list", "audio-files", "clr", ""])
        if let voice { core?.command(["change-list", "audio-files", "append", voice.url.absoluteString]) }
        core?.set("audio-delay", String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), -(voice?.later ?? 0)))
        core?.load(url.absoluteString, headers: headers, at: at)
    }
    func play() { core?.set("pause", "no") }
    func pause() { core?.set("pause", "yes") }
    func seek(_ t: Double) { now.time = t; floater.refresh(); core?.command(["seek", String(format: "%.2f", t), "absolute+exact"]) }
    func patient(_ s: Double) { core?.patient(s) }
    private var pace = 1.0, told = Date.distantPast
    func speed(_ v: Double) { pace = v; core?.set("speed", "\(v)") }
    func pick(_ t: Track?, kind: Track.Kind) { core?.set(kind == .audio ? "aid" : "sid", t?.id ?? "no") }
    func fill(_ on: Bool, whole: Bool) {
        if on, whole, !self.whole { filled = on; learn() }
        filled = on
        self.whole = on && whole
        if !floater.on { core?.set("panscan", on ? "1.0" : "0.0") }
        enlarge(true)
    }
    private func enlarge(_ sure: Bool = false) {
        var z: CGFloat = 1
        if whole, let s = floater.shape {
            let size = CGSize(width: s.0, height: s.1), part = floater.press.part()
            var black = Whole.usual(size)
            if !blacks.isEmpty { black.height = blacks.sorted()[blacks.count / 2] } else if part.minY > 0 || part.minX > 0 { black = CGSize(width: part.minX, height: part.minY) }
            z = Whole.zoom(size, black: black, room: surface.bounds.size)
        }
        guard sure || abs(z - zoom) > 0.002 else { return }
        zoom = z
        if !floater.on { core?.set("video-zoom", String(format: "%.4f", log2(Double(z)))) }
    }
    /// How much black the film itself has above and below: seen in a few bright scenes, while the picture fills the screen.
    private func learn() {
        guard filled, !whole, blacks.count < 5, !floater.on, !floater.ready, let s = floater.shape, surface.bounds.width > 1, surface.bounds.height > 1 else { return }
        let room = surface.bounds.size, k = max(room.width / CGFloat(s.0), room.height / CGFloat(s.1)), tall = CGFloat(s.1) * k
        let w = 48, h = 400
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        f.preferredRange = .standard
        let i = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: f).image { _ in surface.drawHierarchy(in: CGRect(x: 0, y: 0, width: w, height: h), afterScreenUpdates: false) }
        guard let c = i.cgImage, let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.draw(c, in: CGRect(x: 0, y: 0, width: w, height: h))
        func lit(_ y: Int) -> Bool {
            var n = 0
            for x in 0..<w { let p = (y * w + x) * 4; if Int(px[p]) + Int(px[p + 1]) + Int(px[p + 2]) > 66 { n += 1 } }
            return n > 2
        }
        guard let top = (0..<h / 4).first(where: lit), let low = (0..<h / 4).first(where: { lit(h - 1 - $0) }) else { return }      // a dark scene says nothing
        // The same on both sides, or it is part of the scene.
        guard abs(top - low) <= 4 else { return }
        let seen = CGFloat(max(top, low)) / CGFloat(h) * room.height, hidden = (tall - room.height) / 2
        blacks.append(min(0.2, max(0, (hidden + seen) / tall)))
    }
    func subtitles(_ s: SubtitleStyle, delay: Double) {
        style = s
        self.delay = delay
        look()
    }
    private func look() {
        let s = style, small = floater.on || floater.ready
        let room = surface.bounds.size
        core?.scale(small ? s.pip ?? SubtitleStyle.usualPip : s.size, narrow: room.height > 1 ? room.width / room.height : 1)
        core?.set("sub-color", small && bright ? "#999999" : s.tone.hex)
        core?.set("sub-pos", "\(Int(100 - s.height * 100))")
        core?.set("sub-bold", s.strength > 0 ? "yes" : "no")
        core?.set("sub-outline-size", String(format: "%.2f", 1.65 * (s.outline ?? 1)))
        core?.set("sub-delay", String(format: "%.2f", delay))
    }
    /// Nothing may be drawn while the app is behind; the sound goes on if it should.
    func picture(_ on: Bool) { core?.set("vid", on ? "auto" : "no"); if on { core?.comeBack(Int(surface.video.drawableSize.width)) } }
    func stop() {
        tell = nil
        if floater.on { floater.stop() }
        floater.retire()
        core?.quit()
        core = nil
    }
}
