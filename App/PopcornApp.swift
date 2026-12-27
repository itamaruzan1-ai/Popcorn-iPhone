import SwiftUI

/// פופקורן: what to watch, on the iPhone. A title plays here, from the owner's add-ons; on the TV through the remote app; or in Nuvio.
@main
struct PopcornApp: App {
    @UIApplicationDelegateAdaptor(PopcornDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            WatchTodayView()
                .playerHost()
                .handoffAlert()
                .preferredColorScheme(.dark)
                .environment(\.layoutDirection, .rightToLeft)
                .tint(Color(red: 1, green: 0.776, blue: 0.294))
        }
    }
}

/// The few things the shared pages ask about.
final class Store: Sendable {
    static let shared = Store()
    let tmdbKey = "cec4c021a8399b5679d58056647adc22"
    let haptics = true
    let liquidGlass = true
}
