import SwiftUI

/// פופקורן: what to watch, on the iPhone. A title opens in Nuvio on this phone, or on the TV through the remote app.
@main
struct PopcornApp: App {
    var body: some Scene {
        WindowGroup {
            WatchTodayView()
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

/// Nuvio tells nothing about what is watched on this phone, so this stays empty. The pages ask it.
@MainActor
final class Watched {
    static let shared = Watched()
    struct Entry {
        let match: MediaMatch
        var minutes: Double
        var last: Date
        var seen: [String: Double]
        var finished: Int
        var weight: Double
    }
    let entries: [String: Entry] = [:]
    let changes = 0
}
