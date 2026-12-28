import Libmpv
import UIKit

/// A small picture of the moment the finger is on. A second, silent mpv opens the same film and jumps to the nearest whole picture.
@MainActor
final class Glimpse: ObservableObject {
    @Published private(set) var image: UIImage?
    @Published private(set) var looking = false         // the very picture is on its way
    private var peek: Peek?
    private var url: URL?
    private var kept: [Int: UIImage] = [:]
    private var touched = false, wanted = 0.0

    func open(_ s: Source) {
        guard url != s.url else { return }
        close()
        url = s.url
        peek = Peek(s.url.absoluteString, s.headers) { [weak self] at, picture in
            Task { @MainActor in
                guard let self, self.url == s.url else { return }
                let i = UIImage(cgImage: picture)
                if self.kept.count > 150 { self.kept = [:] }
                self.kept[Int(at / 10)] = i
                guard self.touched else { return }
                self.image = i
                if abs(at - self.wanted) < 12 { self.looking = false }
            }
        }
    }
    func look(_ at: Double) {
        touched = true
        wanted = at
        let place = Int(at / 10)
        if let i = kept[place] {
            image = i
            looking = false
            return
        }
        // Until it comes, the closest one that was seen already.
        if let near = kept.keys.min(by: { abs($0 - place) < abs($1 - place) }), abs(near - place) <= 6 { image = kept[near] }
        looking = true
        peek?.look(at)
    }
    func rest() {
        touched = false
        looking = false
        image = nil
    }
    func close() {
        peek?.stop()
        peek = nil
        url = nil
        kept = [:]
        rest()
    }
}

private final class Peek: @unchecked Sendable {
    private let queue = DispatchQueue(label: "popcorn.peek"), drawing = DispatchQueue(label: "popcorn.peek.draw")
    private let done: @Sendable (Double, CGImage) -> Void
    private var mpv: OpaquePointer?, context: OpaquePointer?
    private var ready = false, busy = false, want: Double?, asked = 0.0
    private let lock = NSLock()
    private var size = (w: 480, h: 270), drawn = 0.0

    init(_ url: String, _ headers: [String: String], done: @escaping @Sendable (Double, CGImage) -> Void) {
        self.done = done
        queue.async { self.begin(url, headers) }
    }

    private func begin(_ url: String, _ headers: [String: String]) {
        guard let m = mpv_create() else { return }
        for (k, v) in [("vo", "libmpv"), ("hwdec", "videotoolbox-copy"), ("aid", "no"), ("sid", "no"), ("audio-display", "no"), ("pause", "yes"), ("hr-seek", "no"), ("idle", "yes"), ("keep-open", "yes"),
                       ("cache", "yes"), ("cache-secs", "1"), ("demuxer-readahead-secs", "0"), ("demuxer-max-bytes", "12MiB"), ("demuxer-max-back-bytes", "0"), ("network-timeout", "20"),
                       ("vd-lavc-skiploopfilter", "all"), ("sws-allow-zimg", "no"), ("sws-scaler", "fast-bilinear"), ("load-scripts", "no"), ("config", "no")] { mpv_set_option_string(m, k, v) }
        guard mpv_initialize(m) >= 0 else { return mpv_terminate_destroy(m) }
        let kind = strdup("sw")
        defer { free(kind) }
        var p = [mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: kind), mpv_render_param()]
        guard mpv_render_context_create(&context, m, &p) >= 0, let c = context else { return mpv_terminate_destroy(m) }
        mpv = m
        let me = Unmanaged.passUnretained(self).toOpaque()
        mpv_render_context_set_update_callback(c, { me in
            guard let me else { return }
            let peek = Unmanaged<Peek>.fromOpaque(me).takeUnretainedValue()
            peek.drawing.async { peek.draw() }
        }, me)
        mpv_set_wakeup_callback(m, { me in
            guard let me else { return }
            let peek = Unmanaged<Peek>.fromOpaque(me).takeUnretainedValue()
            peek.queue.async { peek.read() }
        }, me)
        for (k, v) in headers {
            let clean = "\(k): \(v)".replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            if k.lowercased() == "user-agent" { mpv_set_property_string(m, "user-agent", v) } else { command(["change-list", "http-header-fields", "append", clean]) }
        }
        command(["loadfile", url, "replace"])
    }

    private func command(_ args: [String]) {
        guard let m = mpv else { return }
        var c: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
        c.append(nil)
        mpv_command_async(m, 0, &c)
        for p in c { free(UnsafeMutablePointer(mutating: p)) }
    }
    private func text(_ name: String) -> String? {
        guard let m = mpv, let c = mpv_get_property_string(m, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }

    private func read() {
        while let m = mpv, let e = mpv_wait_event(m, 0)?.pointee, e.event_id != MPV_EVENT_NONE {
            switch e.event_id {
            case MPV_EVENT_FILE_LOADED:
                ready = true
                go()
            case MPV_EVENT_VIDEO_RECONFIG:
                if let w = Double(text("video-params/dw") ?? ""), let h = Double(text("video-params/dh") ?? ""), w > 0, h > 0 {
                    let k = 480 / max(w, h), s = (w: max(2, Int(w * k) / 2 * 2), h: max(2, Int(h * k) / 2 * 2))
                    lock.withLock { size = s }
                    if text("vf") ?? "" == "", let f = FilmColors.small(profile: text("current-tracks/video/dolby-vision-profile"), matrix: text("video-params/colormatrix"), light: text("video-params/gamma"), width: s.w, height: s.h) {
                        mpv_set_property_string(m, "vf", f)
                    }
                }
            case MPV_EVENT_PLAYBACK_RESTART:
                busy = false
                go()
            default: break
            }
        }
    }

    func look(_ at: Double) { queue.async { self.want = at; self.go() } }
    /// One jump at a time; what the finger passed over meanwhile is skipped.
    private func go() {
        guard ready, !busy, let to = want else { return }
        want = nil
        busy = true
        asked = to
        lock.withLock { drawn = to }
        command(["seek", String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), to), "absolute+keyframes"])
        let mine = to
        queue.asyncAfter(deadline: .now() + 6) { if self.busy && self.asked == mine { self.busy = false; self.go() } }
    }

    private func draw() {
        guard let c = context, mpv_render_context_update(c) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else { return }
        let (s, at) = lock.withLock { (size, drawn) }
        var row = s.w * 4
        var bytes = [UInt8](repeating: 0, count: row * s.h), measure = [Int32(s.w), Int32(s.h)]
        let format = strdup("bgr0")
        let good = bytes.withUnsafeMutableBytes { b in
            measure.withUnsafeMutableBufferPointer { m in
                withUnsafeMutablePointer(to: &row) { r in
                    var p = [mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: m.baseAddress), mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: format),
                             mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: r), mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: b.baseAddress), mpv_render_param()]
                    return mpv_render_context_render(c, &p) >= 0
                }
            }
        }
        free(format)
        guard good, at > 0, let d = CGDataProvider(data: Data(bytes) as CFData),
              let i = CGImage(width: s.w, height: s.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: s.w * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
        done(at, i)
    }

    /// Itself is kept until both queues have finished with it.
    func stop() {
        queue.async {
            guard let m = self.mpv else { return }
            self.mpv = nil
            mpv_set_wakeup_callback(m, nil, nil)
            self.drawing.sync {
                if let c = self.context {
                    mpv_render_context_set_update_callback(c, nil, nil)
                    mpv_render_context_free(c)
                }
                self.context = nil
            }
            mpv_terminate_destroy(m)
        }
    }
}

/// The processor's side of mpv knows only how to unpack a picture, not what its light means. So films with a wide range (HDR10, HLG, Dolby Vision)
/// pass through a table into the colors of an ordinary screen (tools/dolby.py, tools/hdr.py), and the phone gets a picture that needs no
/// explanation. Profile 5 of Dolby Vision has colors of its own, and a table of its own; the others have a usual picture underneath.
enum FilmColors {
    /// nil: an ordinary film, nothing to do.
    static func small(profile: String?, matrix: String?, light: String?, width: Int, height: Int) -> String? {
        let own = profile == "5", dolby = matrix == "dolbyvision"
        guard own || dolby || light == "pq" || light == "hlg" else { return nil }
        let table = Bundle.main.bundlePath + "/Tables/" + (own ? "dolby" : light == "hlg" ? "hlg" : "pq") + ".cube"
        guard FileManager.default.fileExists(atPath: table) else { return dolby ? "format=dolbyvision=no:colormatrix=bt.2020-ncl" : nil }
        // First a plain label: FFmpeg refuses pictures marked with Dolby's own kinds of color, and then nothing is turned at all.
        var label = "format=colormatrix=bt.2020-ncl"
        if own || dolby { label += ":dolbyvision=no:enhancement-layer=no" }
        if own { label += ":colorlevels=full" }
        let through = ["format=gbrp16", "lut3d=file=\(table):interp=tetrahedral", "format=gbrp"]
        var steps = ["scale=\(width):\(height):flags=bilinear:in_color_matrix=bt2020:out_range=pc"] + through
        if own {
            let same = "in_color_matrix=bt2020:in_range=pc:out_range=pc", squeeze = { (k: String) in "(val-32768)*\(k)+32768" }
            steps = ["scale=\(width):\(height):flags=bilinear:out_color_matrix=bt2020:\(same)", "format=yuv444p16",
                     "lutyuv=y=\(squeeze("0.6")):u=\(squeeze("0.2")):v=\(squeeze("0.2"))", "scale=\(same)"] + through
        }
        return "\(label),lavfi=[\(steps.joined(separator: ","))],format=gamma=bt.1886:primaries=bt.709"
    }
}
