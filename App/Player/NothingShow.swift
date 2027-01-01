import SwiftUI

/// The film can't be played now. That there is no source yet is one thing, and that something went wrong is another: only the second can be tried again.
struct NothingShow: View {
    @ObservedObject var model: PlayerModel
    let poster: UIImage?
    let logo: UIImage?
    let choose: () -> Void
    let episodes: () -> Void
    @ObservedObject private var expect = Expect.shared
    @State private var closed = false           // the notifications are off in the phone
    @State private var asking = false
    @State private var here = false

    private var fault: PlayerModel.Fault { model.fault ?? .unplayable }
    private var none: Bool { fault == .missing || fault == .torrents }
    private var waits: Bool { expect.waits(model.match, model.episode) }

    private var head: String {
        switch fault {
        case .missing, .torrents: "אין מקורות זמינים כרגע"
        case .offline: "אין חיבור לאינטרנט"
        case .silent, .unknown: "החיפוש לא הצליח"
        case .setup: "עוד אין תוספים"
        case .unplayable: "הצפייה לא התחילה"
        }
    }
    private var text: String {
        switch fault {
        case .missing:
            if let e = model.episode, let d = e.date, !d.isEmpty, !e.aired { return "הפרק הזה עוד לא שודר." }
            return model.isTV ? "עדיין לא נמצא מקור לצפייה בפרק הזה." : "עדיין לא נמצא מקור לצפייה בסרט הזה."
        case .torrents: return "נמצאו רק מקורות טורנט, והם לא נתמכים כאן."
        case .offline: return "הצפייה תמשיך לבד כשהחיבור יחזור."
        case .setup: return "מוסיפים אותם בהגדרות של פופקורן."
        case .silent, .unknown, .unplayable: if case .trouble(let t) = model.stage { return t } else { return "" }
        }
    }

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width > g.size.height, high = wide ? min(Pad.on ? 380 : 230, g.size.height * 0.58) : min(Pad.on ? 360 : 225, g.size.height * 0.26)
            Group {
                if wide {
                    HStack(spacing: Pad.on ? 56 : 40) { picture(high); VStack(spacing: 16) { title(wide); message(wide); keys } .frame(maxWidth: 380) }
                } else {
                    VStack(spacing: 0) {
                        picture(high)
                        title(wide).padding(.top, 20)
                        message(wide).padding(.top, 26)
                        keys.padding(.top, 24)
                    }
                    .frame(maxWidth: 420)
                }
            }
            .padding(.horizontal, 32)
            .frame(width: g.size.width, height: g.size.height)
            .opacity(here ? 1 : 0)
            .offset(y: here ? 0 : 14)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .onAppear { withAnimation(.spring(response: 0.55, dampingFraction: 0.86)) { here = true } }
    }

    private func picture(_ high: CGFloat) -> some View {
        ZStack {
            Color(white: 0.15)
            if let poster { Image(uiImage: poster).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(width: high / 1.5, height: high)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.55), radius: 26, y: 12)
        .accessibilityHidden(true)
    }

    private func title(_ wide: Bool) -> some View {
        VStack(spacing: 7) {
            if let logo {
                Image(uiImage: logo).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: Pad.on ? 360 : 240, maxHeight: wide ? 48 : 66).accessibilityLabel(model.title)
            } else {
                Text(model.title).font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.7)
            }
            if let s = model.subtitle { Text(s).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.8) }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func message(_ wide: Bool) -> some View {
        VStack(spacing: 7) {
            Group {
                if none { Burnt() } else {
                    Image(systemName: fault == .offline ? "wifi.slash" : fault == .setup ? "puzzlepiece.extension" : "exclamationmark.icloud")
                        .font(.system(size: 36, weight: .light)).foregroundStyle(.white.opacity(0.75)).frame(height: 56)
                }
            }
            .scaleEffect(wide && !Pad.on ? 0.8 : 1)
            .padding(.bottom, wide ? 0 : 5)
            .accessibilityHidden(true)
            Text(head).font(.title3.weight(.semibold))
            Text(text).font(.subheadline).foregroundStyle(.white.opacity(0.68)).fixedSize(horizontal: false, vertical: true)
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    @ViewBuilder private var keys: some View {
        VStack(spacing: 11) {
            if none {
                // Only where it can really be looked for again.
                if model.match.tmdb != nil, !model.known.isEmpty {
                    key(waits ? "נודיע לך כשיהיה זמין" : "הודע לי כשיהיה זמין", waits ? "bell.badge.fill" : "bell", strong: !waits, notify)
                    if closed {
                        Text("ההתראות של פופקורן כבויות באייפון. לחיצה כאן פותחת את ההגדרות.").font(.footnote).underline().foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
                            .press("לפתוח את הגדרות ההתראות") { if let u = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(u) } }
                    } else if waits {
                        Text("נבדוק מדי פעם, גם כשהאפליקציה סגורה. לחיצה נוספת מבטלת.").font(.footnote).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if model.isTV { key("בחירת פרק אחר", "rectangle.stack", strong: false, episodes) }
            } else if fault != .setup {
                key("נסה שוב", "arrow.clockwise", strong: true) { model.again() }
                if !model.sources.isEmpty { key("בחירת מקור", "list.bullet", strong: false, choose) }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .animation(.easeOut(duration: 0.25), value: waits)
        .animation(.easeOut(duration: 0.25), value: closed)
    }

    private func key(_ name: String, _ icon: String, strong: Bool, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).contentTransition(.symbolEffect(.replace))
            Text(name).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(strong ? .black : .white)
        .padding(.horizontal, 16)
        .frame(width: 260, height: 50)
        .background { if strong { Capsule().fill(.white) } else { Capsule().fill(.white.opacity(0.13)).overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.7)) } }
        .press(name, action)
    }

    private func notify() {
        guard !asking else { return }
        if waits { return expect.drop(model.match, model.episode) }
        asking = true
        Task {
            closed = !(await expect.add(model.match, model.episode, ids: model.known))
            if !closed { Buzz.shared.play(.saved) }
            asking = false
        }
    }
}

/// A glass looks over what was left in the pot: a few burnt ones, with a little smoke. It looks once, and then everything rests.
private struct Burnt: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var begun = Date()
    @State private var rests = false
    private static let long = 4.6

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: rests || still)) { c in
            let t = still || rests ? Self.long : min(Self.long, c.date.timeIntervalSince(begun))
            ZStack {
                smoke(t)
                ForEach(0..<3, id: \.self) { i in
                    Image(uiImage: KernelArt.largeImages[i]).resizable().frame(width: [30, 34, 28][i], height: [30, 34, 28][i])
                        .colorMultiply(Color(red: 0.34, green: 0.22, blue: 0.15)).rotationEffect(.degrees([-20, 35, 110][i]))
                        .offset(x: [-27, 2, 29][i], y: [24, 27, 25][i])
                }
                glass(t)
            }
        }
        .frame(width: 150, height: 86)
        .environment(\.layoutDirection, .leftToRight)
        .task { try? await Task.sleep(nanoseconds: UInt64(Self.long * 1e9)); rests = true }
    }

    private func ease(_ x: Double) -> Double { let u = min(1, max(0, x)); return u * u * (3 - 2 * u) }

    /// To one side, to the other, and up to the middle, and only there it asks.
    private func glass(_ t: Double) -> some View {
        let a = ease((t - 0.2) / 0.7), b = ease((t - 1.1) / 1), c = ease((t - 2.3) / 0.7)
        let x = -30 * a + 62 * b - 28 * c, y = 8 * a - 20 * c, asks = ease((t - 2.8) / 0.4)
        return ZStack {
            Image(systemName: "magnifyingglass").font(.system(size: 46, weight: .light))
            Image(systemName: "questionmark").font(.system(size: 17, weight: .semibold)).offset(x: -4.5, y: -4.5).opacity(asks).scaleEffect(0.6 + 0.4 * asks)
        }
        .foregroundStyle(.white.opacity(0.9))
        .shadow(color: .black.opacity(0.5), radius: 5, y: 2)
        .rotationEffect(.degrees(-9 * a + 16 * b - 7 * c))
        .offset(x: x, y: y)
    }

    private func smoke(_ t: Double) -> some View {
        Canvas { g, size in
            for i in 0..<3 {
                let x0 = size.width / 2 + [-27.0, 2, 29][i], phase = Double(i) * 1.9, up = ease((t - 0.1 * Double(i)) / 1.6)
                var p = Path()
                for k in 0...14 {
                    let u = Double(k) / 14, at = CGPoint(x: x0 + sin(u * 5 + phase - t * 1.7) * 4.5 * u, y: size.height * 0.68 - u * 46 * up)
                    if k == 0 { p.move(to: at) } else { p.addLine(to: at) }
                }
                g.stroke(p, with: .linearGradient(Gradient(colors: [.white.opacity(0.3), .white.opacity(0)]), startPoint: CGPoint(x: x0, y: size.height * 0.68), endPoint: CGPoint(x: x0, y: size.height * 0.68 - 46)),
                         style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            }
        }
        .opacity(1 - 0.65 * ease((t - 3.4) / 1.2))
    }
}
