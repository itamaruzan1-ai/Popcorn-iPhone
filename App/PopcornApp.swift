import SwiftUI

/// פופקורן: what to watch, on the iPhone. A title plays here, from the owner's add-ons; on the TV through the remote app; or in Nuvio.
@main
struct PopcornApp: App {
    @Environment(\.scenePhase) private var phase
    @UIApplicationDelegateAdaptor(PopcornDelegate.self) private var delegate

    init() { Backup.wake() }

    var body: some Scene {
        WindowGroup {
            WatchTodayView()
                .playerHost()
                .handoffAlert()
                .preferredColorScheme(.dark)
                .environment(\.layoutDirection, .rightToLeft)
                .tint(Color(red: 1, green: 0.776, blue: 0.294))
                .task { TVIsland.shared.adopt() }
                .onChange(of: phase) { _, p in if p == .background { TVIsland.shared.away(); away() } }
                .task(id: phase) {
                    guard phase == .active else { return }
                    Turn.shared.again()
                    try? await Task.sleep(nanoseconds: 25_000_000_000)      // the page and its pictures come first
                    guard !Task.isCancelled else { return }
                    // On its own: leaving the app doesn't cut it in the middle.
                    Task { @MainActor in
                        await Expect.shared.look()
                        await Ahead.shared.refresh()
                        await WidgetFeed.shared.update()
                    }
                }
                .onOpenURL { u in if u.isFileURL { SentFile.take(u) } else { Routes.open(u) } }
        }
        .backgroundTask(.appRefresh(Ahead.task)) { await Ahead.shared.behind() }
    }

    /// The widgets hear where the film stopped, and the copies are kept.
    private func away() {
        Ahead.askForTime()
        var task = UIBackgroundTaskIdentifier.invalid
        func end() { if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid } }
        task = UIApplication.shared.beginBackgroundTask { end() }
        Task { @MainActor in
            try? await Backup.save()
            await WidgetFeed.shared.update()
            end()
        }
    }
}

/// The few things the shared pages ask about.
final class Store: Sendable {
    static let shared = Store()
    let tmdbKey = "cec4c021a8399b5679d58056647adc22"
    let liquidGlass = true
}
