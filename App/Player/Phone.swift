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
    var mobile: Bool { lock.withLock { expensive } }
    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            lock.withLock { self.expensive = p.usesInterfaceType(.cellular) }
        }
        monitor.start(queue: DispatchQueue(label: "popcorn.network"))
    }
}

/// The pages stand upright; only the player turns.
final class PopcornDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var turns: UIInterfaceOrientationMask = .portrait
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.turns }

    @MainActor static func turn(_ to: UIInterfaceOrientationMask, now: UIInterfaceOrientationMask? = nil) {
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

struct AirPlayKey: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = true
        v.tintColor = .white
        v.activeTintColor = UIColor(red: 1, green: 0.776, blue: 0.294, alpha: 1)
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}
