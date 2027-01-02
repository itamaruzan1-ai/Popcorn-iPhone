import CoreHaptics
import SwiftUI
import UIKit

/// What the hand feels. Every meaning has one pattern of its own and always the same one; small and short for what happens often, richer only for
/// what is worth a celebration; each together with what is seen in that very moment. All of it can be changed in the settings.
@MainActor
final class Buzz {
    static let shared = Buzz()

    enum Group: String, CaseIterable, Identifiable {
        case touch, gestures, popcorn, intros, moments, trouble
        var id: String { rawValue }
        var key: String { "buzz." + rawValue }
        var name: String {
            switch self {
            case .touch: "לחיצות ובחירות"
            case .gestures: "מחוות בנגן"
            case .popcorn: "אנימציית הפופקורן"
            case .intros: "פתיחי הסטרימינג"
            case .moments: "רגעים מיוחדים"
            case .trouble: "תקלות"
            }
        }
        var about: String {
            switch self {
            case .touch: "כפתורים, תפריטים, אהבתי ושמירה"
            case .gestures: "דילוג, מהירות כפולה, נעילה וגרירה על ציר הזמן"
            case .popcorn: "ההתחממות, הפיצוצים והפוסטר שנפתח לסרט"
            case .intros: "בפתיח של Netflix,‏ HBO,‏ Disney+‎ והאחרים, ביחד עם הצליל והתמונה"
            case .moments: "מעבר לדיבוב עברי, חזרה לשמע המקורי ומכשיר שהתחבר"
            case .trouble: "כשסרט לא נפתח"
            }
        }
        var symbol: String {
            switch self {
            case .touch: "hand.tap"
            case .gestures: "hand.draw"
            case .popcorn: "popcorn"
            case .intros: "play.tv"
            case .moments: "sparkles"
            case .trouble: "exclamationmark.triangle"
            }
        }
        /// To feel it in the settings.
        @MainActor var sample: Pattern {
            switch self {
            case .touch: .press
            case .gestures: .lock
            case .popcorn: WaitLook.now == .bag ? .burst(landing: true) : .finale(landing: true)
            case .intros: .intro("Netflix-Clean")
            case .moments: .hebrew
            case .trouble: .failure
            }
        }
    }

    enum Pattern {
        case tick, press, firm
        case liked, saved
        case hop(forward: Bool), hold, lock, notch(CGFloat)
        case boil, pop(Double), landed, finale(landing: Bool), burst(landing: Bool)
        case hebrew, original, success
        case intro(String)
        case failure

        var group: Group {
            switch self {
            case .tick, .press, .firm, .liked, .saved: .touch
            case .hop, .hold, .lock, .notch: .gestures
            case .boil, .pop, .landed, .finale, .burst: .popcorn
            case .hebrew, .original, .success: .moments
            case .intro: .intros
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
        // It stays awake as long as the app is on the screen: one that has to wake up first comes late, and what comes late feels weak.
        e.isAutoShutdownEnabled = false
        e.resetHandler = { [weak e] in try? e?.start() }
        e.stoppedHandler = { [weak e] _ in Task { @MainActor in if let e, Buzz.shared.engine === e { Buzz.shared.engine = nil } } }
        try? e.start()
        engine = e
    }
    func present(_ on: Bool) {
        if on { warm() } else { engine?.stop(); engine = nil }
    }

    private var running: CHHapticPatternPlayer?
    /// The opening was skipped.
    func hush() { try? running?.stop(atTime: CHHapticTimeImmediate); running = nil }

    /// `from`: the film of an opening is already that far.
    func play(_ p: Pattern, sample: Bool = false, from: Double = 0) {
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
            var all = full(p)
            if from > 0 {
                all = all.filter { $0.relativeTime >= from }
                all.forEach { $0.relativeTime -= from }
            }
            guard !all.isEmpty else { return }
            let player = try engine.makePlayer(with: CHHapticPattern(events: all, parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
            if case .intro = p { running = player }
        } catch { self.engine = nil }
    }

    /// How it feels: a clean knock, or a round push. Only the hand can tell which is better, so it can be chosen.
    enum Feel: String, CaseIterable, Identifiable {
        case crisp, even, deep
        static let key = "buzz.feel"
        var id: String { rawValue }
        var name: String { switch self { case .crisp: "חד"; case .even: "מאוזן"; case .deep: "עמוק" } }
        static var now: Feel { UserDefaults.standard.string(forKey: key).flatMap(Feel.init) ?? .crisp }
        func sharp(_ x: Double) -> Double { switch self { case .crisp: 0.5 + 0.5 * x; case .even: 0.25 + 0.7 * x; case .deep: 0.7 * x } }
    }

    /// Nothing long lies under a tap: that is what makes it dull. Only the deep one has a little of it.
    private func full(_ p: Pattern) -> [CHHapticEvent] {
        let all = events(p)
        switch p {
        case .pop, .landed, .notch: return all
        default: break
        }
        guard Feel.now == .deep else { return all }
        return all.flatMap { e -> [CHHapticEvent] in
            guard e.type == .hapticTransient else { return [e] }
            func value(_ id: CHHapticEvent.ParameterID) -> Float { e.eventParameters.first { $0.parameterID == id }?.value ?? 0.5 }
            return [e, CHHapticEvent(eventType: .hapticContinuous, parameters: [.init(parameterID: .hapticIntensity, value: value(.hapticIntensity) * 0.8), .init(parameterID: .hapticSharpness, value: value(.hapticSharpness))],
                                     relativeTime: e.relativeTime, duration: 0.03)]
        }
    }

    /// Short taps, and a few sustained ones. Sharp is hard and precise, dull is soft and round.
    private func events(_ p: Pattern) -> [CHHapticEvent] {
        let s = Self.strength
        /// The hand hardly feels the lower half, so everything is lifted into the upper one, and the order between weak and strong stays.
        func felt(_ x: Double) -> Double { s < 0.9 ? x * 0.8 : min(1, pow(x, s > 1.2 ? 0.45 : 0.65)) }
        let feel = Feel.now
        func tap(_ at: Double, _ strong: Double, _ sharp: Double) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticTransient, parameters: [.init(parameterID: .hapticIntensity, value: Float(felt(strong))), .init(parameterID: .hapticSharpness, value: Float(feel.sharp(sharp)))], relativeTime: at)
        }
        func hum(_ at: Double, _ long: Double, _ strong: Double, _ sharp: Double, rise: Double = 0, fall: Double = 0) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticContinuous, parameters: [.init(parameterID: .hapticIntensity, value: Float(felt(strong))), .init(parameterID: .hapticSharpness, value: Float(feel.sharp(sharp))),
                                                                     .init(parameterID: .attackTime, value: Float(rise)), .init(parameterID: .releaseTime, value: Float(fall))], relativeTime: at, duration: long)
        }
        switch p {
        case .tick: return [tap(0, 0.42, 0.7)]
        case .press: return [tap(0, 0.65, 0.7)]
        case .firm: return [tap(0, 0.95, 0.6)]
        case .liked: return [tap(0, 0.5, 0.3), tap(0.13, 0.95, 0.35)]              // a heartbeat
        case .saved: return [tap(0, 0.35, 0.7), tap(0.1, 0.8, 0.25)]               // put down
        // One soft touch: it comes again and again, and two knocks in a row rattle.
        case .hop(let forward): return [tap(0, forward ? 0.36 : 0.32, forward ? 0.3 : 0.22)]
        case .hold: return [tap(0, 0.3, 0.6), tap(0.06, 0.5, 0.6), tap(0.13, 0.95, 0.65)]
        case .lock: return [tap(0, 1, 0.95), tap(0.07, 0.4, 0.3)]                   // the bolt, and it settles
        case .notch(let way): return [tap(0, 0.25 + 0.35 * Double(way), 0.4 + 0.4 * Double(way))]
        case .boil: return [hum(0, 0.3, 0.45, 0.1, rise: 0.26, fall: 0.05), tap(0.31, 0.95, 0.4)]
        case .pop(let strong): return [tap(0, strong * .random(in: 0.65...1), .random(in: 0.35...0.8))]
        case .landed: return [tap(0, 0.6, 0.15)]                                    // on something soft
        case .finale(let landing):
            // It rises with the poster, and lands with it.
            return [tap(0, 0.3, 0.4), tap(0.2, 0.42, 0.45), tap(0.38, 0.54, 0.5), tap(0.54, 0.66, 0.55)] + (landing ? [tap(0.85, 0.95, 0.35), hum(0.86, 0.16, 0.35, 0.1, fall: 0.14)] : [])
        case .burst(let landing):
            // The paper strains, gives way, and what flew out comes down around it. Then the poster lands.
            return [tap(0, 0.3, 0.9), tap(0.06, 0.42, 0.95), tap(0.14, 1, 0.35), hum(0.15, 0.16, 0.42, 0.1, fall: 0.14)]
                + [(0.3, 0.42), (0.38, 0.36), (0.45, 0.3), (0.54, 0.26), (0.65, 0.2)].map { tap($0.0, $0.1, 0.6) } + (landing ? [tap(1.03, 0.9, 0.35)] : [])
        case .hebrew: return [tap(0, 0.45, 0.45), tap(0.12, 0.6, 0.55), tap(0.26, 1, 0.65)]
        case .original: return [tap(0, 0.8, 0.55), tap(0.14, 0.4, 0.4)]
        case .success: return [tap(0, 0.4, 0.45), tap(0.1, 0.62, 0.55), tap(0.22, 1, 0.6)]
        // The places were measured in the sound of each film, and looked at in its picture.
        case .intro(let name):
            switch name {
            case "Netflix-Clean", "netflix": return [tap(0.57, 1, 0.4), tap(0.72, 0.9, 0.3)]          // ta-dum, and nothing after it
            case "Apple-TV-Smooth", "apple": return [hum(1.15, 0.95, 0.26, 0.15, rise: 0.9), tap(2.12, 0.95, 0.4), hum(2.14, 0.8, 0.34, 0.1, fall: 0.7), tap(2.82, 0.35, 0.5), tap(3.54, 0.3, 0.5)]
            case "Hulu-Originals": return [tap(0.43, 0.95, 0.45), hum(0.45, 0.45, 0.35, 0.15, fall: 0.35), tap(0.9, 0.4, 0.8), tap(2.2, 0.55, 0.6)]
            case "hulu": return [tap(1.94, 0.55, 0.8), tap(2.42, 1, 0.45), hum(2.44, 0.6, 0.35, 0.15, fall: 0.5)]
            // Nothing long and no rumble: the star lights up, sparkles go with the light along the arch, light as dust, and it lands.
            case "Disney-Plus": return [tap(2.03, 0.6, 0.85)]
                + [(2.2, 0.14), (2.33, 0.18), (2.45, 0.22), (2.56, 0.25), (2.66, 0.22), (2.75, 0.18), (2.83, 0.14)].map { tap($0.0, $0.1, 1) } + [tap(3.03, 0.9, 0.6)]
            case "disney": return [(0.48, 0.14), (0.59, 0.18), (0.69, 0.22), (0.78, 0.18)].map { tap($0.0, $0.1, 1) } + [tap(0.97, 0.9, 0.6)]
            case "HBO-Original", "hbo": return [tap(0.15, 1, 0.3), hum(0.17, 0.95, 0.5, 0.1, fall: 0.8)]
            // Every star that passes, and then the mountain.
            case "Paramount-Plus", "paramount": return [tap(0.19, 0.3, 0.9), tap(0.63, 0.3, 0.9), tap(1.07, 0.35, 0.9), tap(1.77, 0.38, 0.85), tap(2.27, 0.55, 0.6), tap(2.51, 0.6, 0.6), tap(3.29, 1, 0.35), hum(3.31, 0.7, 0.36, 0.1, fall: 0.6)]
            // One for each step that rises.
            case "Prime-Video", "prime": return [tap(1.12, 0.35, 0.4), tap(1.5, 0.48, 0.35), tap(1.72, 0.5, 0.35), tap(2.16, 0.55, 0.35), hum(2.55, 0.5, 0.28, 0.2, rise: 0.45), tap(3.07, 1, 0.4), hum(3.09, 0.7, 0.36, 0.1, fall: 0.6)]
            case "MGM-Plus", "mgm": return [hum(2.15, 0.75, 0.32, 0.2, rise: 0.7), tap(2.93, 1, 0.3), hum(2.95, 0.5, 0.42, 0.1, fall: 0.45), tap(3.43, 0.35, 0.8)]
            case "Peacock", "peacock": return [tap(0.23, 0.75, 0.3), hum(0.25, 0.3, 0.3, 0.1, fall: 0.25), tap(1.16, 1, 0.5), hum(1.18, 0.6, 0.32, 0.15, fall: 0.5)]
            // The logos that are drawn: it grows, and lands.
            default: return [hum(0.08, 0.42, 0.22, 0.2, rise: 0.38), tap(0.52, 0.85, 0.45), hum(0.54, 0.3, 0.25, 0.1, fall: 0.28)]
            }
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
    @AppStorage(Buzz.Feel.key) private var feel = Buzz.Feel.crisp

    var body: some View {
        SettingsForm {
            Section {
                Toggle("רטט", isOn: $on)
                if on {
                    Picker("עוצמה", selection: $strength) { ForEach(Buzz.strengths, id: \.0) { Text($0.1).tag($0.0) } }
                        .pickerStyle(.segmented)
                    Picker("תחושה", selection: $feel) { ForEach(Buzz.Feel.allCases) { Text($0.name).tag($0) } }
                        .pickerStyle(.segmented)
                }
            } footer: { Text("עובד רק כשהרטט פעיל גם בהגדרות האייפון, תחת \"צלילים ורטט\".") }
            if on {
                Section {
                    ForEach(Buzz.Group.allCases) { GroupRow(group: $0) }
                } header: { Text("איפה") } footer: { Text("לחיצה על שורה מדגימה איך זה מרגיש.") }
            }
        }
        .navigationTitle("משוב ורטט")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { Buzz.shared.warm() }
        .onChange(of: strength) { _, _ in Buzz.shared.play(.success, sample: true) }
        .onChange(of: feel) { _, _ in Buzz.shared.play(.success, sample: true) }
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
