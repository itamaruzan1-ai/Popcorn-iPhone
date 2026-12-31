import CoreHaptics
import SwiftUI
import UIKit

/// What the hand feels. Every meaning has one pattern of its own and always the same one; small and short for what happens often, richer only for
/// what is worth a celebration; each together with what is seen in that very moment. All of it can be changed in the settings.
@MainActor
final class Buzz {
    static let shared = Buzz()

    enum Group: String, CaseIterable, Identifiable {
        case touch, gestures, popcorn, moments, trouble
        var id: String { rawValue }
        var key: String { "buzz." + rawValue }
        var name: String {
            switch self {
            case .touch: "לחיצות ובחירות"
            case .gestures: "מחוות בנגן"
            case .popcorn: "אנימציית הפופקורן"
            case .moments: "רגעים מיוחדים"
            case .trouble: "תקלות"
            }
        }
        var about: String {
            switch self {
            case .touch: "כפתורים, תפריטים, אהבתי ושמירה"
            case .gestures: "דילוג, מהירות כפולה, נעילה וגרירה על ציר הזמן"
            case .popcorn: "ההתחממות, הפיצוצים והפוסטר שנפתח לסרט"
            case .moments: "מעבר לדיבוב עברי, חזרה לשמע המקורי ומכשיר שהתחבר"
            case .trouble: "כשסרט לא נפתח"
            }
        }
        var symbol: String {
            switch self {
            case .touch: "hand.tap"
            case .gestures: "hand.draw"
            case .popcorn: "popcorn"
            case .moments: "sparkles"
            case .trouble: "exclamationmark.triangle"
            }
        }
        /// To feel it in the settings.
        @MainActor var sample: Pattern {
            switch self {
            case .touch: .press
            case .gestures: .lock
            case .popcorn: .finale(landing: true)
            case .moments: .hebrew
            case .trouble: .failure
            }
        }
    }

    enum Pattern {
        case tick, press, firm
        case liked, saved
        case hop(forward: Bool), hold, lock, notch(CGFloat)
        case boil, pop(Double), landed, finale(landing: Bool)
        case hebrew, original, success
        case failure

        var group: Group {
            switch self {
            case .tick, .press, .firm, .liked, .saved: .touch
            case .hop, .hold, .lock, .notch: .gestures
            case .boil, .pop, .landed, .finale: .popcorn
            case .hebrew, .original, .success: .moments
            case .failure: .trouble
            }
        }
    }

    /// iPads have no engine for it.
    static let possible = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    static let strengths: [(Double, String)] = [(0.6, "עדין"), (1, "רגיל"), (1.4, "חזק")]

    private var engine: CHHapticEngine?
    private var lastPop = Date.distantPast

    private static func flag(_ k: String) -> Bool { UserDefaults.standard.object(forKey: k) as? Bool ?? true }
    private static var strength: Double { UserDefaults.standard.object(forKey: "buzz.strength") as? Double ?? 1 }
    static func on(_ g: Group) -> Bool { possible && flag("buzz") && flag(g.key) }

    /// Awake before the first one, so that it isn't late.
    func warm() {
        guard Self.possible, Self.flag("buzz"), engine == nil else { return }
        guard let e = try? CHHapticEngine() else { return }
        e.playsHapticsOnly = true           // the sound of the film is not its business
        e.isAutoShutdownEnabled = true
        e.resetHandler = { [weak e] in try? e?.start() }
        try? e.start()
        engine = e
    }

    func play(_ p: Pattern, sample: Bool = false) {
        guard Self.possible, sample || Self.on(p.group) else { return }
        switch p {
        case .pop, .landed:
            // Single kernels, never a buzz: what comes too close after another is only seen.
            guard Date().timeIntervalSince(lastPop) > 0.055 else { return }
            lastPop = Date()
        default: break
        }
        warm()
        guard let engine else { return }
        do {
            try engine.start()
            try engine.makePlayer(with: CHHapticPattern(events: events(p), parameters: [])).start(atTime: CHHapticTimeImmediate)
        } catch { self.engine = nil }
    }

    /// Short taps, and a few sustained ones. Sharp is hard and precise, dull is soft and round.
    private func events(_ p: Pattern) -> [CHHapticEvent] {
        let s = Self.strength
        func tap(_ at: Double, _ strong: Double, _ sharp: Double) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticTransient, parameters: [.init(parameterID: .hapticIntensity, value: Float(min(1, strong * s))), .init(parameterID: .hapticSharpness, value: Float(sharp))], relativeTime: at)
        }
        func hum(_ at: Double, _ long: Double, _ strong: Double, _ sharp: Double, rise: Double = 0, fall: Double = 0) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticContinuous, parameters: [.init(parameterID: .hapticIntensity, value: Float(min(1, strong * s))), .init(parameterID: .hapticSharpness, value: Float(sharp)),
                                                                     .init(parameterID: .attackTime, value: Float(rise)), .init(parameterID: .releaseTime, value: Float(fall))], relativeTime: at, duration: long)
        }
        switch p {
        case .tick: return [tap(0, 0.38, 0.65)]
        case .press: return [tap(0, 0.55, 0.75)]
        case .firm: return [tap(0, 0.75, 0.5)]
        case .liked: return [tap(0, 0.45, 0.3), tap(0.11, 0.75, 0.35)]              // a heartbeat
        case .saved: return [tap(0, 0.35, 0.7), tap(0.07, 0.6, 0.25)]               // put down
        case .hop(let forward): return forward ? [tap(0, 0.35, 0.5), tap(0.055, 0.65, 0.8)] : [tap(0, 0.65, 0.8), tap(0.055, 0.35, 0.5)]
        case .hold: return [hum(0, 0.12, 0.4, 0.3, rise: 0.1), tap(0.13, 0.75, 0.6)]
        case .lock: return [tap(0, 1, 0.95), tap(0.07, 0.4, 0.3)]                   // the bolt, and it settles
        case .notch(let way): return [tap(0, 0.25 + 0.35 * Double(way), 0.4 + 0.4 * Double(way))]
        case .boil: return [hum(0, 0.3, 0.45, 0.1, rise: 0.26, fall: 0.05), tap(0.31, 0.95, 0.4)]
        case .pop(let strong): return [tap(0, strong * .random(in: 0.65...1), .random(in: 0.35...0.8))]
        case .landed: return [tap(0, 0.6, 0.15)]                                    // on something soft
        case .finale(let landing):
            // It rises with the poster, and lands with it.
            return [tap(0, 0.3, 0.4), tap(0.2, 0.42, 0.45), tap(0.38, 0.54, 0.5), tap(0.54, 0.66, 0.55)] + (landing ? [tap(0.85, 0.95, 0.35), hum(0.86, 0.16, 0.35, 0.1, fall: 0.14)] : [])
        case .hebrew: return [tap(0, 0.45, 0.45), tap(0.12, 0.6, 0.55), tap(0.26, 1, 0.6), hum(0.27, 0.22, 0.4, 0.15, fall: 0.2)]
        case .original: return [tap(0, 0.8, 0.55), tap(0.14, 0.4, 0.4)]
        case .success: return [tap(0, 0.5, 0.5), tap(0.12, 0.9, 0.65)]
        case .failure: return [tap(0, 0.7, 0.1), tap(0.13, 0.7, 0.1), tap(0.3, 0.45, 0.05)]
        }
    }
}

/// The names that the shared pages use.
@MainActor
enum Haptics {
    static func tick() { Buzz.shared.play(.tick) }
    static func tap() { Buzz.shared.play(.tick) }
    static func click() { Buzz.shared.play(.press) }
    static func strong() { Buzz.shared.play(.firm) }
    static func pop(_ strength: Double) { Buzz.shared.play(.pop(strength)) }
    static func liked() { Buzz.shared.play(.liked) }
    static func saved() { Buzz.shared.play(.saved) }
}

struct BuzzPage: View {
    @AppStorage("buzz") private var on = true
    @AppStorage("buzz.strength") private var strength = 1.0

    var body: some View {
        Form {
            Section {
                Toggle("רטט", isOn: $on)
                if on {
                    Picker("עוצמה", selection: $strength) { ForEach(Buzz.strengths, id: \.0) { Text($0.1).tag($0.0) } }
                        .pickerStyle(.segmented)
                }
            } footer: { Text("עובד רק כשהרטט פעיל גם בהגדרות האייפון, תחת \"צלילים ורטט\".") }
            if on {
                Section {
                    ForEach(Buzz.Group.allCases) { GroupRow(group: $0) }
                } header: { Text("איפה") } footer: { Text("לחיצה על שורה מדגימה איך זה מרגיש.") }
            }
        }
        .navigationTitle("רטט")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { Buzz.shared.warm() }
        .onChange(of: strength) { _, _ in Buzz.shared.play(.success, sample: true) }
        .onChange(of: on) { _, now in if now { Buzz.shared.play(.success, sample: true) } }
    }

    private struct GroupRow: View {
        let group: Buzz.Group
        @AppStorage private var on: Bool
        init(group: Buzz.Group) {
            self.group = group
            _on = AppStorage(wrappedValue: true, group.key)
        }
        var body: some View {
            Toggle(isOn: $on) {
                Button { Buzz.shared.play(group.sample, sample: true) } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name).foregroundStyle(Color.primary)
                            Text(group.about).font(.caption).foregroundStyle(Color.secondary)
                        }
                    } icon: { Image(systemName: group.symbol) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
