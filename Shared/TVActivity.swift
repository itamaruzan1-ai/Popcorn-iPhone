import ActivityKit
import AppIntents
import Foundation

/// What the Dynamic Island and the lock screen show after a film was thrown to the TV.
struct TVAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var subtitle: String?
        var waiting = false         // the TV still looks for it
        var playing: Bool
        var start: Date             // when it would have begun, without pauses
        var end: Date               // when it ends if nobody stops it
        var left: Int               // seconds to go; what counts while it is paused
        var progress: Double        // 0...1, for a paused bar
        var poster: Data?           // tiny: all of this may weigh 4 KB at most
        var more = false            // there is a next episode
        var series = false
        var posterFile: String?     // a sharper picture, in the folder shared with the widgets
        var logoFile: String?       // the title as its own logo, there too
    }

    static func file(_ name: String) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedGroup.name)?.appendingPathComponent(name)
    }
}

/// The keys in it. They run inside the app, which stays closed.
enum TVAct: String, AppEnum {
    case play, pause, back, forward, next, louder, softer, mute
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "פעולה"
    static var caseDisplayRepresentations: [TVAct: DisplayRepresentation] = [
        .play: "נגינה", .pause: "השהיה", .back: "אחורה 10", .forward: "קדימה 10", .next: "הפרק הבא", .louder: "הגברה", .softer: "הנמכה", .mute: "השתקה",
    ]
}

struct TVActIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "פופקורן – שליטה בטלוויזיה"
    static var isDiscoverable: Bool = false

    @Parameter(title: "פעולה")
    var act: TVAct

    init() {}
    init(_ a: TVAct) { act = a }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await TVIsland.shared.press(act)
        #endif
        return .result()
    }
}
