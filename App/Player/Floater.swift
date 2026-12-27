import AVFoundation
import AVKit
import CoreText
import UIKit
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
    var ended: () -> Void = {}
    var failed: () -> Void = {}
    var play: (Bool) -> Void = { _ in }
    var jump: (Double) -> Void = { _ in }
    var state: () -> (time: Double, length: Double, paused: Bool) = { (0, 0, false) }
    let press = FramePress()
    private var controller: AVPictureInPictureController?
    private var attempt: Task<Void, Never>?

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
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
        prepare()
        press.black(width, height)
        controller?.invalidatePlaybackState()
    }
    private var shape: (Int, Int)?

    /// Over the picture of the page, which stands still from now on. Its own black hides the last scene.
    private func above() { place(1) }
    private func place(_ z: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.zPosition = z
        CATransaction.commit()
    }

    /// The frames are asked for; the window opens with the first of them.
    func begin() {
        on = true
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

    func stop() { controller?.stopPictureInPicture() }
    func refresh() { controller?.invalidatePlaybackState() }

    /// Back in the page: the picture of the page is there again, so this one steps aside.
    func hide() {
        place(-1)
        if let s = shape { prime(s.0, s.1) }        // ready for the next time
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
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        onMain {
            on = false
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
    private var words = "", size = 1.3, drawn: (key: String, image: CGImage)?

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
            self.shape = Shape(width: max(2, width), height: max(2, height))
            self.pool = nil
            defer { self.shape = mine; self.pool = had }
            guard let b = self.buffer() else { return }
            CVPixelBufferLockBaseAddress(b, [])
            if let p = CVPixelBufferGetBaseAddress(b) { memset(p, 0, CVPixelBufferGetBytesPerRow(b) * CVPixelBufferGetHeight(b)) }
            CVPixelBufferUnlockBaseAddress(b, [])
            if let s = self.sample(b) { self.output(s) }
        }
    }

    func waitForFirst() { queue.async { self.waiting = true } }
    func say(_ text: String, size: Double) { queue.async { self.words = text; self.size = size } }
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
        if done >= 0 { write(b) }
        CVPixelBufferUnlockBaseAddress(b, [])
        mpv_render_context_report_swap(c)
        guard done >= 0, let s = sample(b) else { return }
        output(s)
        if waiting { waiting = false; first() }
    }

    private func buffer() -> CVPixelBuffer? {
        if pool == nil {
            let a: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: shape.width, kCVPixelBufferHeightKey: shape.height,
                                      kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferBytesPerRowAlignmentKey: 64]
            CVPixelBufferPoolCreate(nil, nil, a as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var b: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
        // Frames made by the processor keep the film's own scale of light; the phone is told which, and does the rest.
        let name = shape.pq ? CGColorSpace.itur_2100_PQ : shape.hlg ? CGColorSpace.itur_2100_HLG : CGColorSpace.itur_709
        if let b, let space = CGColorSpace(name: name) {
            CVBufferSetAttachment(b, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
            if shape.pq || shape.hlg {
                CVBufferSetAttachment(b, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(b, kCVImageBufferTransferFunctionKey, shape.pq ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ : kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
            }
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
        guard !words.isEmpty, let i = picture(), let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: shape.width, height: shape.height, bitsPerComponent: 8,
                                                                 bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpaceCreateDeviceRGB(),
                                                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        c.draw(i, in: CGRect(x: (shape.width - i.width) / 2, y: Int(Double(shape.height) * 0.04), width: i.width, height: i.height))
    }

    /// Drawn once for as long as they stay.
    private func picture() -> CGImage? {
        let key = "\(size)|\(words)"
        if let d = drawn, d.key == key { return d.image }
        let points = Double(min(shape.height, shape.width * 9 / 16)) * 0.072 * size, style = NSMutableParagraphStyle()
        style.alignment = .center
        style.baseWritingDirection = SubtitleFile.rightToLeft(words) ? .rightToLeft : .leftToRight
        // White on the scale of a film with a wide range would be as bright as the sun.
        let white = UIColor(white: shape.pq ? 0.6 : shape.hlg ? 0.75 : 1, alpha: 1)
        let looks: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: points, weight: .bold), .foregroundColor: white, .paragraphStyle: style]
        let edge = looks.merging([.strokeColor: UIColor.black, .strokeWidth: 16.0, .foregroundColor: UIColor.black]) { $1 }
        let room = CGSize(width: Double(shape.width) * 0.94, height: Double(shape.height) * 0.7)
        let text = NSAttributedString(string: words, attributes: looks)
        let need = text.boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let all = CGSize(width: room.width.rounded(), height: min(room.height, need.height + points * 0.4).rounded(.up))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        let i = UIGraphicsImageRenderer(size: all, format: f).image { _ in
            let r = CGRect(origin: CGPoint(x: 0, y: points * 0.2), size: CGSize(width: all.width, height: all.height))
            NSAttributedString(string: words, attributes: edge).draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            text.draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }.cgImage
        if let i { drawn = (key, i) }
        return i
    }
}
