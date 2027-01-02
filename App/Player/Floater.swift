import AVFoundation
import AVKit
import CoreText
import UIKit
import VideoToolbox
import Libmpv

/// The phone asks on the main thread, as far as is known; if it ever doesn't, it waits a moment instead of breaking.
private func onMain<T: Sendable>(_ f: @MainActor () -> T) -> T {
    if Thread.isMainThread { return MainActor.assumeIsolated(f) }
    return DispatchQueue.main.sync { MainActor.assumeIsolated(f) }
}

/// The floating window for what mpv plays. In the background the phone allows no drawing with the graphics chip, so there mpv hands over
/// small frames made by the processor, with the words already in them, and they go to the window one by one.
@MainActor
final class Floater: NSObject {
    let layer = AVSampleBufferDisplayLayer()
    fileprivate(set) var on = false             // the window is open, or on its way
    private(set) var ready = false              // the frames are here; the phone opens the window when the app is left
    var open: Bool { controller?.isPictureInPictureActive == true }
    var started: () -> Void = {}
    var closing: () -> Void = {}
    var ended: () -> Void = {}
    var failed: () -> Void = {}
    var play: (Bool) -> Void = { _ in }
    var jump: (Double) -> Void = { _ in }
    var state: () -> (time: Double, length: Double, paused: Bool) = { (0, 0, false) }
    let press = FramePress()
    /// The black behind the window's own picture, over the one of the page that stands still meanwhile.
    let mat = CALayer()
    private var controller: AVPictureInPictureController?
    private var attempt: Task<Void, Never>?
    private var begun = Date.distantPast, misses = 0

    /// The phone doesn't always say that the window was closed, and then it is still thought to be open: the film goes on with no picture anywhere,
    /// and the next time no window comes. The controller itself knows. true: it was so, and now it is put right.
    func wake() -> Bool {
        guard on, !open, Date().timeIntervalSince(begun) > 9 else { return false }
        attempt?.cancel()
        on = false
        return true
    }

    /// While the film runs the window has to be possible at any moment. If the phone says for a few seconds that it isn't, everything is made anew.
    func check() {
        guard !on, !ready, let c = controller else { return }
        if c.isPictureInPicturePossible { misses = 0; return }
        misses += 1
        guard misses >= 3 else { return }
        misses = -12                            // not again and again, where it can't be helped
        retire()
        layer.sampleBufferRenderer.flush()
        if let s = shape { prime(s.0, s.1) }
    }

    /// Only one may wait for the app to be left.
    func retire() {
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.delegate = nil
        controller = nil
    }

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        mat.backgroundColor = UIColor.black.cgColor
        mat.zPosition = 0.5
        mat.isHidden = true
        layer.zPosition = -1                // under the picture of the page, but always there and never empty: see prime
        let out = layer.sampleBufferRenderer
        press.output = { sample in
            if out.status == .failed || out.requiresFlushToResumeDecoding { out.flush() }
            out.enqueue(sample)
        }
        press.first = { [weak self] in
            Task { @MainActor in
                guard let self, self.on || self.ready else { return }
                self.above()
                self.openNow()
            }
        }
    }

    /// The phone decides whether to open the window at the very moment the app is left, and only for a layer that already shows something and
    /// plays. So as long as the film runs a black picture of its shape waits here, under the real one.
    func prime(_ width: Int, _ height: Int) {
        guard !on, !ready else { return }
        shape = (width, height)
        shaped()
        prepare()
        press.black(width, height)
        controller?.invalidatePlaybackState()
    }
    private(set) var shape: (Int, Int)?
    /// The place of the film may be another one now.
    var shaped: () -> Void = {}

    /// The scene of this very moment takes the place of the black, so that the window opens with the film in it and not empty.
    func still(_ page: UIView, filled: Bool, zoom: CGFloat = 1) {
        guard !on, let s = shape, page.bounds.width > 1 else { return }
        let all = CGSize(width: s.0, height: s.1), room = page.bounds
        var r = AVMakeRect(aspectRatio: all, insideRect: room)
        if filled {
            let k = max(room.width / r.width, room.height / r.height) * zoom
            r = CGRect(x: room.midX - r.width * k / 2, y: room.midY - r.height * k / 2, width: r.width * k, height: r.height * k)
        }
        let cut = press.rim(s.0, s.1), k = all.width / r.width
        let size = CGSize(width: max(2, s.0 - cut.left - cut.right), height: max(2, s.1 - cut.top - cut.bottom))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        f.preferredRange = .standard
        let i = UIGraphicsImageRenderer(size: size, format: f).image { _ in
            page.drawHierarchy(in: CGRect(x: -r.minX * k - CGFloat(cut.left), y: -r.minY * k - CGFloat(cut.top), width: room.width * k, height: room.height * k), afterScreenUpdates: false)
        }
        if let c = i.cgImage { press.show(c) }
    }

    /// Over the picture of the page, which stands still from now on. Its own black hides the last scene.
    private func above() { place(1) }
    private func place(_ z: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.zPosition = z
        mat.isHidden = z < 0
        CATransaction.commit()
    }

    /// Where the film itself is in the page, without its black. The window flies out of this place and back into it. When it was the whole page, the
    /// phone filled what was left of it with the film, large and blurred, until the window was gone.
    func spot(in room: CGRect, filled: Bool, zoom: CGFloat = 1) -> CGRect {
        guard let s = shape, s.0 > 1, s.1 > 1, room.width > 1, room.height > 1 else { return room }
        var r = AVMakeRect(aspectRatio: CGSize(width: s.0, height: s.1), insideRect: room)
        if filled { let k = max(room.width / r.width, room.height / r.height) * zoom; r = CGRect(x: room.midX - r.width * k / 2, y: room.midY - r.height * k / 2, width: r.width * k, height: r.height * k) }
        let u = press.part()
        return CGRect(x: r.minX + u.minX * r.width, y: r.minY + u.minY * r.height, width: r.width * u.width, height: r.height * u.height)
    }

    /// The frames are asked for; the window opens with the first of them.
    func begin() {
        on = true
        begun = Date()
        ready = false
        prepare()
        press.waitForFirst()
        attempt?.cancel()
        attempt = Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled, controller?.isPictureInPictureActive != true { giveUp() }
        }
    }

    /// The controller has to be there before the app is left: only then does the phone open the window by itself.
    func prepare() {
        guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let c = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        controller = c
    }

    /// The app is being left. The frames begin to come now; whoever only looked at the notifications comes back to the page.
    func standBy() {
        prepare()
        ready = true
        press.waitForFirst()
        controller?.invalidatePlaybackState()
    }
    func standDown() { ready = false }

    private func openNow() {
        guard on else { return }
        controller?.invalidatePlaybackState()
        Task {
            for _ in 0..<20 {
                guard on, let c = controller, !c.isPictureInPictureActive else { return }
                if c.isPictureInPicturePossible { return c.startPictureInPicture() }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    private func giveUp() {
        guard on else { return }
        on = false
        failed()
    }

    /// It is on its way back already, by its own key. Asked to close once more in the middle of it, the phone begins the flight again, larger, and the picture jumps.
    private var leaving = Date.distantPast
    func stop() {
        guard Date().timeIntervalSince(leaving) > 3 else { return }
        controller?.stopPictureInPicture()
    }
    func refresh() { controller?.invalidatePlaybackState() }

    /// Back in the page: the picture of the page is there again, so this one steps aside.
    func hide() {
        place(-1)
        // Ready for the next time. Not at once: the window may still be seen for a moment, and the black would flash in it.
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            if !on, !ready, let s = shape { prime(s.0, s.1) }
        }
    }
}

extension Floater: AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        onMain {
            attempt?.cancel()
            on = true
            ready = false
            above()
            started()
        }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        onMain { if !ready { giveUp() } }
    }
    nonisolated func pictureInPictureControllerWillStopPictureInPicture(_ c: AVPictureInPictureController) { onMain { leaving = Date(); closing() } }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        onMain {
            on = false
            leaving = .distantPast
            ended()
        }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { done(true) }

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) { onMain { play(playing) } }
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        onMain {
            let s = state()
            guard s.length > 0 else { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
            // The window counts by the clock of the phone.
            let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            return CMTimeRange(start: CMTime(seconds: now - s.time, preferredTimescale: 600), duration: CMTime(seconds: s.length, preferredTimescale: 600))
        }
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { onMain { state().paused } }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval by: CMTime) async { await MainActor.run { jump(by.seconds) } }
}

/// Takes frames from mpv, one at a time, on a queue of its own: nothing else of mpv may be called there.
final class FramePress: @unchecked Sendable {
    struct Shape { var width = 960, height = 540, pq = false, hlg = false }

    fileprivate var output: (CMSampleBuffer) -> Void = { _ in }
    fileprivate var first: () -> Void = {}
    private let queue = DispatchQueue(label: "popcorn.frames", qos: .userInteractive)
    private var context: OpaquePointer?
    private var shape = Shape()
    private var pool: CVPixelBufferPool?
    private var waiting = true
    private var words = "", size = 1.3, style = SubtitleStyle(), drawn: (key: String, image: CGImage)?

    // MARK: black that is part of the film

    /// Many films are stored with black above and below. In the small window there is no room to waste, so it is cut away: only what was
    /// black in many bright pictures. When a taller scene comes (IMAX in the middle of a film) the window grows back at once.
    struct Rim: Equatable { var top = 0, bottom = 0, left = 0, right = 0 }
    private var cut = Rim(), least: Rim?, looks = 0, count = 0, cutPool: (size: (Int, Int), pool: CVPixelBufferPool)?
    func forget() { queue.async { self.cut = Rim(); self.least = nil; self.looks = 0 } }

    private func look(_ b: CVPixelBuffer) {
        count += 1
        guard looks < 14 || count % 5 == 0, let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return }
        let w = shape.width, h = shape.height, row = CVPixelBufferGetBytesPerRow(b), dark = 26
        func lit(_ x: Int, _ y: Int) -> Bool { let p = base + y * row + x * 4; return Int(p[0]) + Int(p[1]) + Int(p[2]) > dark * 3 }
        func rowLit(_ y: Int) -> Bool { var n = 0; for x in stride(from: 2, to: w, by: 6) where lit(x, y) { n += 1 }; return n * 6 > w / 40 }
        func columnLit(_ x: Int) -> Bool { var n = 0; for y in stride(from: 2, to: h, by: 6) where lit(x, y) { n += 1 }; return n * 6 > h / 40 }
        var r = Rim()
        while r.top < h / 2, !rowLit(r.top) { r.top += 1 }
        guard r.top < h / 4 else { return }             // a dark scene says nothing
        while r.bottom < h / 4, !rowLit(h - 1 - r.bottom) { r.bottom += 1 }
        while r.left < w / 4, !columnLit(r.left) { r.left += 1 }
        while r.right < w / 4, !columnLit(w - 1 - r.right) { r.right += 1 }
        guard r.bottom < h / 4, r.left < w / 4, r.right < w / 4 else { return }
        let l = least ?? r
        least = Rim(top: min(l.top, r.top), bottom: min(l.bottom, r.bottom), left: min(l.left, r.left), right: min(l.right, r.right))
        looks += 1
        guard looks >= 14, let m = least else { return }
        // The same on both sides, or it is part of the scene. A line or two is only a soft edge.
        let v = min(m.top, m.bottom), s = min(m.left, m.right)
        cut = Rim(top: v > 1 ? (v + 1) / 2 * 2 : 0, bottom: v > 1 ? (v + 1) / 2 * 2 : 0, left: s > 1 ? (s + 1) / 2 * 2 : 0, right: s > 1 ? (s + 1) / 2 * 2 : 0)
    }

    private func trimmed(_ b: CVPixelBuffer) -> CVPixelBuffer {
        guard cut != Rim(), let from = CVPixelBufferGetBaseAddress(b) else { return b }
        let w = shape.width - cut.left - cut.right, h = shape.height - cut.top - cut.bottom
        if cutPool == nil || cutPool!.size != (w, h) { if let p = made(w, h) { cutPool = ((w, h), p) } else { return b } }
        guard let n = fresh(cutPool!.pool) else { return b }
        CVPixelBufferLockBaseAddress(n, [])
        defer { CVPixelBufferUnlockBaseAddress(n, []) }
        guard let to = CVPixelBufferGetBaseAddress(n) else { return b }
        let a = CVPixelBufferGetBytesPerRow(b), z = CVPixelBufferGetBytesPerRow(n)
        for y in 0..<h { memcpy(to + y * z, from + (y + cut.top) * a + cut.left * 4, w * 4) }
        return n
    }

    /// From mpv's own queue, before its output is changed.
    func attach(_ m: OpaquePointer, _ s: Shape) -> Bool {
        queue.sync {
            shape = s
            pool = nil
            drawn = nil
            if context != nil { return true }
            let kind = strdup("sw")
            defer { free(kind) }
            var p = [mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: kind), mpv_render_param()]
            guard mpv_render_context_create(&context, m, &p) >= 0, let c = context else { return false }
            mpv_render_context_set_update_callback(c, { me in
                guard let me else { return }
                Unmanaged<FramePress>.fromOpaque(me).takeUnretainedValue().wake()
            }, Unmanaged.passUnretained(self).toOpaque())
            return true
        }
    }

    /// Before mpv itself is closed.
    func detach() {
        queue.sync {
            guard let c = context else { return }
            mpv_render_context_set_update_callback(c, nil, nil)
            mpv_render_context_free(c)
            context = nil
        }
    }

    func black(_ width: Int, _ height: Int) {
        queue.async {
            let mine = self.shape, had = self.pool
            // In the shape the window had the last time, without the black.
            let known = width == mine.width && height == mine.height ? self.cut : Rim()
            self.shape = Shape(width: max(2, width - known.left - known.right), height: max(2, height - known.top - known.bottom))
            self.pool = nil
            defer { self.shape = mine; self.pool = had }
            guard let b = self.buffer() else { return }
            CVPixelBufferLockBaseAddress(b, [])
            if let p = CVPixelBufferGetBaseAddress(b) { memset(p, 0, CVPixelBufferGetBytesPerRow(b) * CVPixelBufferGetHeight(b)) }
            CVPixelBufferUnlockBaseAddress(b, [])
            if let s = self.sample(b) { self.output(s) }
        }
    }

    /// What is cut away of a picture of this size. Asked only while no frames come.
    func rim(_ width: Int, _ height: Int) -> Rim { queue.sync { width == shape.width && height == shape.height ? cut : Rim() } }

    /// The part of the picture that isn't black, in shares of it.
    func part() -> CGRect {
        queue.sync {
            let w = CGFloat(max(1, shape.width)), h = CGFloat(max(1, shape.height))
            return CGRect(x: CGFloat(cut.left) / w, y: CGFloat(cut.top) / h, width: max(0.1, 1 - CGFloat(cut.left + cut.right) / w), height: max(0.1, 1 - CGFloat(cut.top + cut.bottom) / h))
        }
    }

    /// One picture that is ready, with the words of this moment.
    func show(_ i: CGImage) {
        queue.async {
            let mine = self.shape, had = self.pool, words = self.drawn
            self.shape = Shape(width: i.width, height: i.height)
            self.pool = nil
            self.drawn = nil
            defer { self.shape = mine; self.pool = had; self.drawn = words }
            guard let b = self.buffer() else { return }
            CVPixelBufferLockBaseAddress(b, [])
            if let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                                 space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            }
            self.write(b)
            CVPixelBufferUnlockBaseAddress(b, [])
            if let s = self.sample(b) { self.output(s) }
        }
    }

    /// The last scene the window showed, without the words: the page writes its own.
    private var last: CVPixelBuffer?
    func latest() -> CGImage? {
        guard let b = queue.sync(execute: { last }) else { return nil }
        var i: CGImage?
        VTCreateCGImageFromCVPixelBuffer(b, options: nil, imageOut: &i)
        return i
    }
    private func remember(_ b: CVPixelBuffer) {
        guard !words.isEmpty else { last = b; return }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
        if copies == nil || copies!.size != (w, h) { copies = made(w, h).map { ((w, h), $0) } }
        guard let p = copies?.pool, let n = fresh(p), let from = CVPixelBufferGetBaseAddress(b) else { return }
        CVPixelBufferLockBaseAddress(n, [])
        if let to = CVPixelBufferGetBaseAddress(n) {
            let a = CVPixelBufferGetBytesPerRow(b), z = CVPixelBufferGetBytesPerRow(n)
            for y in 0..<h { memcpy(to + y * z, from + y * a, w * 4) }
        }
        CVPixelBufferUnlockBaseAddress(n, [])
        last = n
    }
    private var copies: (size: (Int, Int), pool: CVPixelBufferPool)?

    func waitForFirst() { queue.async { self.waiting = true } }
    func say(_ text: String, size: Double, style: SubtitleStyle) { queue.async { self.words = text; self.size = size; self.style = style } }
    private func wake() { queue.async { self.next() } }

    private func next() {
        guard let c = context, mpv_render_context_update(c) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0, let b = buffer() else { return }
        CVPixelBufferLockBaseAddress(b, [])
        var measure: [Int32] = [Int32(shape.width), Int32(shape.height)], row = CVPixelBufferGetBytesPerRow(b)
        let format = strdup("bgra")
        let done = measure.withUnsafeMutableBufferPointer { m in
            withUnsafeMutablePointer(to: &row) { r in
                var p = [mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: m.baseAddress), mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: format),
                         mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: r), mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: CVPixelBufferGetBaseAddress(b)),
                         mpv_render_param()]
                return mpv_render_context_render(c, &p)
            }
        }
        free(format)
        var out = b
        if done >= 0 {
            look(b)
            out = trimmed(b)
            if out !== b { CVPixelBufferLockBaseAddress(out, []) }
            remember(out)
            write(out)
            if out !== b { CVPixelBufferUnlockBaseAddress(out, []) }
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        mpv_render_context_report_swap(c)
        guard done >= 0, let s = sample(out) else { return }
        output(s)
        if waiting { waiting = false; first() }
    }

    private func buffer() -> CVPixelBuffer? {
        if pool == nil { pool = made(shape.width, shape.height) }
        return pool.flatMap(fresh)
    }
    private func made(_ w: Int, _ h: Int) -> CVPixelBufferPool? {
        let a: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                                  kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferBytesPerRowAlignmentKey: 64]
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, a as CFDictionary, &p)
        return p
    }
    private func fresh(_ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var b: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
        // The frames are in ordinary colors, and say so in full: a label with a part missing is left to the phone's guess.
        let name = shape.pq ? CGColorSpace.itur_2100_PQ : shape.hlg ? CGColorSpace.itur_2100_HLG : CGColorSpace.sRGB
        if let b {
            let wide = shape.pq || shape.hlg
            if let space = CGColorSpace(name: name) { CVBufferSetAttachment(b, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate) }
            CVBufferSetAttachment(b, kCVImageBufferColorPrimariesKey, wide ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(b, kCVImageBufferTransferFunctionKey, shape.pq ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
                                  : shape.hlg ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        }
        return b
    }

    private func sample(_ b: CVPixelBuffer) -> CMSampleBuffer? {
        var kind: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: b, formatDescriptionOut: &kind)
        guard let kind else { return nil }
        var time = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid), s: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: b, formatDescription: kind, sampleTiming: &time, sampleBufferOut: &s)
        if let s, let list = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            // mpv already waited for the right moment.
            let d = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return s
    }

    // MARK: the words of the add-ons

    private func write(_ b: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
        guard !words.isEmpty, let i = picture(), let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8,
                                                                 bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpaceCreateDeviceRGB(),
                                                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        c.draw(i, in: CGRect(x: (w - i.width) / 2, y: Int(Double(h) * 0.065), width: i.width, height: i.height))
    }

    /// Drawn once for as long as they stay.
    private func picture() -> CGImage? {
        let key = "\(size)|\(style.letters)\(style.strength)|\(style.outline ?? 1)|\(words)"
        if let d = drawn, d.key == key { return d.image }
        let points = Double(min(shape.height, shape.width * 9 / 16)) * 0.072 * size, line = NSMutableParagraphStyle()
        line.alignment = .center
        line.baseWritingDirection = SubtitleFile.rightToLeft(words) ? .rightToLeft : .leftToRight
        // White on the scale of a film with a wide range would be as bright as the sun.
        let white = UIColor(white: shape.pq ? 0.6 : shape.hlg ? 0.75 : 1, alpha: 1)
        let looks: [NSAttributedString.Key: Any] = [.font: style.font(points), .foregroundColor: white, .paragraphStyle: line]
        let room = CGSize(width: Double(shape.width) * 0.94, height: Double(shape.height) * 0.7)
        let text = NSAttributedString(string: words, attributes: looks)
        let need = text.boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let all = CGSize(width: room.width.rounded(), height: min(room.height, need.height + points * 0.4).rounded(.up))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        let i = UIGraphicsImageRenderer(size: all, format: f).image { ctx in
            let r = CGRect(origin: CGPoint(x: 0, y: points * 0.2), size: CGSize(width: all.width, height: all.height))
            // The same thin edge and soft shade as over the large picture, and not a line drawn around the letters.
            let edge = style.outline ?? 1, k = points / 25
            for (dark, radius) in [(0.4 * min(1, edge), 5 * edge), (min(1, 0.6 * edge), 1.2 * edge), (min(1, 0.9 * edge), 0.8 * edge)] where edge > 0 {
                ctx.cgContext.setShadow(offset: .zero, blur: 2 * radius * k, color: UIColor.black.withAlphaComponent(dark).cgColor)
                text.draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
            ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            text.draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }.cgImage
        if let i { drawn = (key, i) }
        return i
    }
}
