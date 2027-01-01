import AVFoundation
import SwiftUI

/// What is seen while a source is looked for: corn thrown into a pot, or a bag that swells in the microwave.
enum WaitLook: String, CaseIterable, Identifiable {
    case pot, bag
    static let key = "popcornShow"
    var id: String { rawValue }
    var name: String { self == .pot ? "סיר" : "מיקרוגל" }
    static var now: WaitLook { UserDefaults.standard.string(forKey: key).flatMap(WaitLook.init) ?? .bag }
}

/// The bag was simulated as real paper and drawn frame by frame: first it swells, then it is torn. Every frame is opened only shortly before it is shown.
final class BagFrames: @unchecked Sendable {
    static let swelling = 78, tearing = 31
    /// The part of the drawn picture that the files hold, and where the full bag itself lies in the whole picture. In shares of it.
    static let crop = CGRect(x: 0.10741, y: 0.14048, width: 0.75, height: 0.69048)
    static let bag = CGRect(x: 0.146, y: 0.263, width: 0.698, height: 0.476), ratio = 840.0 / 1080

    private static func file(_ name: String) -> String? { Bundle.main.path(forResource: name, ofType: "webp", inDirectory: "Bag") }
    private static func load(_ name: String) -> UIImage? { file(name).flatMap(UIImage.init(contentsOfFile:)).map { $0.preparingForDisplay() ?? $0 } }
    /// For the settings.
    static let face: UIImage? = load("c64")
    static let corn: [UIImage] = (1...16).compactMap { load(String(format: "k%02d", $0)) }

    private let lock = NSLock(), work = DispatchQueue(label: "bag", qos: .userInitiated)
    private var ready: [Int: UIImage] = [:], asked = Set<Int>()
    private var last: UIImage?

    /// The frame, or the one before it when it isn't open yet. The torn ones come after the closed ones.
    func frame(_ n: Int, ahead: Int = 5) -> UIImage? {
        let all = Self.swelling + Self.tearing, n = min(all - 1, max(0, n))
        for i in n...min(all - 1, n + ahead) { want(i) }
        return lock.withLock {
            for i in ready.keys where i < Self.swelling && (i < n - 4 || i > n + 9) { ready[i] = nil; asked.remove(i) }
            if let i = ready[n] { last = i } else if last == nil { last = ready.min { abs($0.key - n) < abs($1.key - n) }?.value }
            return last
        }
    }
    /// It is about to be torn: that goes fast, so all of it is opened now.
    func prepare() { for i in (Self.swelling - 1)..<(Self.swelling + Self.tearing) { want(i) } }
    private func want(_ i: Int) {
        guard lock.withLock({ asked.insert(i).inserted }) else { return }
        work.async { [self] in
            let image = Self.load(i < Self.swelling ? String(format: "c%02d", i) : String(format: "o%02d", i - Self.swelling))
            lock.withLock { if asked.contains(i) { ready[i] = image } }
        }
    }
}

/// Small sounds of popping, and the soft burst. They go with the picture, and can be turned off.
@MainActor
final class PopSound {
    static let shared = PopSound(), key = "popSound"
    private var pops: [AVAudioPlayer] = [], burst: AVAudioPlayer?
    private var on: Bool { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }

    func warm() {
        guard on, pops.isEmpty else { return }
        func player(_ n: String) -> AVAudioPlayer? {
            guard let u = Bundle.main.url(forResource: n, withExtension: "wav", subdirectory: "Bag"), let p = try? AVAudioPlayer(contentsOf: u) else { return nil }
            p.prepareToPlay()
            return p
        }
        pops = (1...8).compactMap { player("pop-\($0)") }
        burst = player("burst")
    }
    func pop(_ strong: Double, _ side: Double) {
        guard on, let p = pops.filter({ !$0.isPlaying }).randomElement() else { return }
        p.volume = Float(0.08 + 0.34 * strong)
        p.pan = Float(max(-0.6, min(0.6, side)))
        p.currentTime = 0
        p.play()
    }
    /// The file begins with the paper straining; the burst itself is a third of a second into it.
    func tear(in seconds: Double) {
        guard on, let b = burst else { return }
        b.volume = 0.5
        b.currentTime = max(0, 0.35 - seconds)
        b.play()
    }
    func rest() { pops = []; burst = nil }
}

/// The life of the bag: how full it is, every kernel that hits the paper from within, and what flies out of it at the end.
@MainActor
final class BagWorld {
    struct Pop { let at: Date, strong, x: Double }
    struct Bit { let after, x, y, vx, vy, near, turn, spin, flip, phase, size: Double; let kind: Int, front: Bool }
    /// From "there is a film" to the tear.
    static let strain = 0.14
    let frames = BagFrames()
    private(set) var pops: [Pop] = []
    private(set) var bits: [Bit] = []
    private var level = 0.0, last: Date?, next: Date?, atEnd: Double?

    func reset() { pops = []; bits = []; level = 0; last = nil; next = nil; atEnd = nil }

    /// `e`: seconds since the film is there, or less than zero. Gives back what popped now.
    func advance(_ now: Date, hot: Bool, e: Double) -> Pop? {
        let dt = min(0.1, last.map { now.timeIntervalSince($0) } ?? 0)
        last = now
        if e >= 0 {
            if atEnd == nil { atEnd = level; frames.prepare(); scatter() }
            level = min(1, (atEnd ?? 0) + (1 - (atEnd ?? 0)) * e / (Self.strain * 0.75))
            return nil
        }
        // While it looks it fills slowly and never quite; when there is something to open it goes on to almost full.
        level += ((hot ? 0.94 : 0.62) - level) * (1 - exp(-dt * (hot ? 0.95 : 0.24)))
        if hot { frames.prepare() }
        pops.removeAll { now.timeIntervalSince($0.at) > 0.5 }
        if next == nil { next = now.addingTimeInterval(0.35) }
        guard let n = next, now >= n else { return nil }
        let gap = (0.62 - 0.5 * level) * (hot ? 0.75 : 1)
        next = now.addingTimeInterval(gap * .random(in: 0.4...1.6))
        let p = Pop(at: now, strong: .random(in: 0.35...1) * (0.55 + 0.45 * level), x: .random(in: -1...1))
        pops.append(p)
        return p
    }

    private func scatter() {
        bits = (0..<120).map { i in
            let front = i % 9 == 0, n = Double(i / 9), way = front ? (n * 0.618).truncatingRemainder(dividingBy: 1) - 0.5 : 0
            let angle = i % 2 == 0 ? Double.random(in: -1.35...1.35) : Double.random(in: -0.7...0.7), speed = Double.random(in: 420...1900) * (1 - 0.18 * abs(angle))
            return Bit(after: Self.strain + 0.04 + (i < 90 ? -log(Double.random(in: 0.02...1)) * 0.11 : .random(in: 0.1...0.5)), x: front ? way * 190 : .random(in: -130...130), y: .random(in: -18...22),
                       vx: front ? way * 1500 + .random(in: -70...70) : sin(angle) * speed * 0.66, vy: front ? -.random(in: 650...1900) : -cos(angle) * speed, near: front ? .random(in: 1.5...2.6) : .random(in: 0.1...1),
                       turn: .random(in: 0...6.28), spin: .random(in: 1.5...9) * (Bool.random() ? 1 : -1), flip: .random(in: 2...13), phase: .random(in: 0...6.28), size: .random(in: 36...66), kind: .random(in: 0..<16), front: front)
        }
        .sorted { $0.near < $1.near }
    }

    /// What is drawn now, and how the whole bag stands: turned, lifted and strained.
    func pose(_ now: Date, _ e: Double) -> (image: UIImage?, turn: Double, lift: Double, strain: Double) {
        if e >= Self.strain {
            let i = min(BagFrames.tearing - 1, Int((e - Self.strain) * 30 * 1.15))
            return (frames.frame(BagFrames.swelling + i), 0, 0, 0)
        }
        var kick = 0.0, turn = 0.0, lift = 0.0
        for p in pops {
            let d = now.timeIntervalSince(p.at)
            guard d >= 0, d < 0.4 else { continue }
            kick += p.strong * exp(-d * 11) * sin(d * 42)
            turn += p.strong * (p.x < 0 ? -1 : 1) * exp(-d * 17) * cos(d * 46) * 0.9
            lift += p.strong * exp(-d * 14) * abs(sin(d * 24)) * 5
        }
        let press = e > 0 ? min(1, e / Self.strain) : 0
        return (frames.frame(Int((level * Double(BagFrames.swelling - 1) + kick * 2.6).rounded())), turn + press * 0.9 * sin(now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100) * 88), lift, press)
    }
}

/// The bag on its warm plate. `room` is where the full bag itself stands.
struct BagView: View {
    let world: BagWorld, room: CGRect, now: Date, e: Double

    var body: some View {
        let p = world.pose(now, e), b = BagFrames.bag, c = BagFrames.crop
        let w = room.width / b.width, h = w * BagFrames.ratio, x0 = room.minX - b.minX * w, y0 = room.maxY - b.maxY * h
        let gone = min(1, max(0, (e - 0.62) / 0.24))
        return ZStack {
            Ellipse().fill(.black.opacity(0.75)).frame(width: room.width * 0.96, height: room.height * 0.34).blur(radius: 13).position(x: room.midX + 4, y: room.maxY - room.height * 0.09)
            if let i = p.image {
                Image(uiImage: i).resizable().frame(width: w * c.width, height: h * c.height)
                    .scaleEffect(x: 1 + 0.025 * p.strain, y: 1 + 0.06 * p.strain, anchor: .init(x: 0.5, y: 0.85))
                    .rotationEffect(.degrees(p.turn), anchor: .init(x: 0.5, y: 0.8))
                    .position(x: x0 + (c.minX + c.width / 2) * w, y: y0 + (c.minY + c.height / 2) * h - p.lift)
            }
            if e >= BagWorld.strain {
                RadialGradient(colors: [Color(red: 1, green: 0.86, blue: 0.6), .clear], center: .center, startRadius: 0, endRadius: room.width * 0.75)
                    .frame(width: room.width * 1.5, height: room.width * 1.5).position(x: room.midX, y: room.midY).opacity(0.5 * exp(-(e - BagWorld.strain) * 13)).blendMode(.plusLighter)
            }
        }
        .opacity(1 - gone)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Every kernel flies in an arc of its own, turns at its own pace, and turns over.
struct BagCorn: View {
    let world: BagWorld, room: CGRect, e: Double, front: Bool

    var body: some View {
        Canvas { ctx, size in
            guard e > BagWorld.strain, e < 1.6 else { return }
            let art = BagFrames.corn.map { ctx.resolve(Image(uiImage: $0)) }, k = Double(room.width) / 510
            guard art.count == 16 else { return }
            let fade = front ? 1 - min(1, max(0, (e - 0.92) / 0.28)) : 1 - min(1, max(0, (e - 0.66) / 0.3))
            guard fade > 0 else { return }
            for b in world.bits where b.front == front {
                let s = e - b.after
                guard s > 0 else { continue }
                let x = Double(room.midX) + (b.x + b.vx * s * (front ? 0.8 : 1)) * k, y = Double(room.minY) + Double(room.height) * 0.28 + (b.y + b.vy * s * (front ? 1.05 : 0.9) + 1550 * s * s * (front ? 0.5 : 0.62)) * k
                let side = b.size * (front ? 1 + b.near * s * 1.9 : 0.75 + 0.35 * b.near) * k
                guard y < Double(size.height) + side, side < 420 else { continue }
                var c = ctx
                c.opacity = fade
                if front, side > 150 { c.addFilter(.blur(radius: (side - 150) / 26)) }
                c.translateBy(x: x, y: y)
                c.rotate(by: .radians(b.turn + b.spin * s * (1 - 0.25 * min(1, s))))
                c.scaleBy(x: 1, y: 0.62 + 0.38 * abs(cos(b.phase + b.flip * s)))
                c.draw(art[b.kind], in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
