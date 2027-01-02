import UserNotifications
import AVKit
import MediaPlayer
import Network
import SwiftUI

/// On the mobile network large files are left alone.
final class NetState: @unchecked Sendable {
    static let shared = NetState()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var expensive = false
    private var there = true
    private var seen: (speed: Double, at: Date)?
    var mobile: Bool { lock.withLock { expensive } }
    /// Slower than this may be too slow for some film. Above it a short test can't tell how fast the network really is.
    static let plenty = 2_500_000.0
    /// Bytes a second, when it was seen to be weak in the last minutes.
    var weak: Double? { lock.withLock { seen.flatMap { Date().timeIntervalSince($0.at) < 240 && $0.speed < Self.plenty ? $0.speed : nil } } }

    /// Asks the network itself, not the source: a picture of the film from where all the pictures come. Bytes a second, or nil when nobody answers.
    func measure(_ picture: URL?) async -> Double? {
        guard lock.withLock({ there }) else { return nil }
        let name = picture?.lastPathComponent ?? "", url = URL(string: "https://image.tmdb.org/t/p/original/\(name)")!
        guard let v = await Meter().run(url) else { return nil }
        lock.withLock { seen = (v, Date()) }
        return v
    }
    /// Until there is an answer again.
    func back(_ picture: URL?) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if await measure(picture) != nil { return }
        }
    }

    /// Up to a million and a half bytes, or four seconds. The clock begins with the first of them.
    private final class Meter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private var got = 0, first: Date?, answered = false
        private var done: CheckedContinuation<Double?, Never>?
        private var session: URLSession?
        private let queue = OperationQueue()

        func run(_ url: URL) async -> Double? {
            queue.maxConcurrentOperationCount = 1
            return await withCheckedContinuation { k in
                queue.addOperation {
                    self.done = k
                    let c = URLSessionConfiguration.ephemeral
                    c.timeoutIntervalForRequest = 7
                    c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                    let s = URLSession(configuration: c, delegate: self, delegateQueue: self.queue)
                    self.session = s
                    s.dataTask(with: url).resume()
                }
                queue.schedule(after: .init(Date().addingTimeInterval(8))) { self.finish() }
            }
        }
        private func finish() {
            guard let k = done else { return }
            done = nil
            session?.invalidateAndCancel()
            let t = first.map { Date().timeIntervalSince($0) } ?? 0
            // A small answer says only that there is a network.
            k.resume(returning: !answered ? nil : got > 60_000 || t > 2 ? Double(got) / max(t, 0.05) : NetState.plenty)
        }
        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            answered = true
            completionHandler(.allow)
        }
        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) {
            let now = Date()
            if first == nil { first = now }
            got += d.count
            if got > 1_500_000 || now.timeIntervalSince(first ?? now) > 4 { finish() }
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { finish() }
    }
    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            lock.withLock { self.expensive = p.usesInterfaceType(.cellular); self.there = p.status != .unsatisfied }
        }
        monitor.start(queue: DispatchQueue(label: "popcorn.network"))
    }
}

/// On the phone the pages stand upright; only the player turns.
final class PopcornDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = AlertTaps.shared
        return true
    }
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession id: String, completionHandler: @escaping () -> Void) {
        Downloads.shared.awake = completionHandler
    }
    @MainActor static var turns: UIInterfaceOrientationMask = Pad.on ? .all : .portrait
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.turns }

    /// Only these from now on, also on an iPad; nothing turns by it.
    @MainActor static func hold(_ to: UIInterfaceOrientationMask) {
        turns = to
        for w in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows) {
            var c = w.rootViewController
            while let v = c { v.setNeedsUpdateOfSupportedInterfaceOrientations(); c = v.presentedViewController }
        }
    }

    @MainActor static func turn(_ to: UIInterfaceOrientationMask, now: UIInterfaceOrientationMask? = nil) {
        guard !Pad.on else { return }          // an iPad is turned by hand, and every page fits both ways
        turns = to
        for s in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for w in s.windows {
                var c = w.rootViewController
                while let v = c { v.setNeedsUpdateOfSupportedInterfaceOrientations(); c = v.presentedViewController }
            }
            s.requestGeometryUpdate(.iOS(interfaceOrientations: now ?? to)) { _ in }
        }
    }
}

/// The phone's own volume. iOS lets an app move it only through this control, which stays out of sight.
struct VolumeKnob: UIViewRepresentable {
    @MainActor static weak var slider: UISlider?
    @MainActor static var level: Float {
        get { AVAudioSession.sharedInstance().outputVolume }
        set { slider?.setValue(min(1, max(0, newValue)), animated: false); slider?.sendActions(for: .valueChanged) }
    }
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
        v.isUserInteractionEnabled = false
        Self.slider = v.subviews.compactMap { $0 as? UISlider }.first
        return v
    }
    func updateUIView(_ v: MPVolumeView, context: Context) {}
}
