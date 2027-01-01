import SwiftUI

/// The smart translation in the list of subtitles. White until it is turned on, and then its colors light up, in the frame and in the logo.
/// It moves only while something is being made.
struct SmartRow: View {
    @ObservedObject var model: PlayerModel
    let makers: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var sweep: CGFloat = -0.4
    @State private var down = false
    @State private var held = false             // the long press opened the menu
    @State private var wait: Task<Void, Never>?

    private var maker: Maker { model.maker }
    private var making: PlayerModel.Making { model.making(maker) }
    private var on: Bool { model.wears(maker) }
    private var lit: Bool { model.lit(maker) }
    private var works: Bool { if case .working = making { return true }; return making == .preparing }
    private var line: String {
        switch making {
        case .idle: return model.poor ?? maker.by
        case .preparing: return "מכין את התרגום…"
        case .working(let p): return "מתרגם לעברית… \(Int(p * 100))%"
        case .ready: return on ? maker.by : "התרגום מוכן"
        case .failed(let why): return "התרגום נכשל · \(why)"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                // The finger that is lifted after a long press is not a tap.
                if held { held = false; return }
                wait?.cancel()
                Haptics.tick()
                model.smart()
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        Image(maker.plain).resizable().scaledToFit().opacity(lit ? 0 : 1)
                        Image(maker.icon).resizable().scaledToFit().opacity(lit ? 1 : 0).scaleEffect(lit || still ? 1 : 0.6)
                    }
                    .frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("תרגום חכם לעברית").font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                            if maker == .gemini { Text("AI").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white).padding(.horizontal, 5).frame(height: 14)
                                    .background(Capsule().fill(LinearGradient(colors: [maker.colors[0], maker.colors[1], maker.colors[2]], startPoint: .leading, endPoint: .trailing)).opacity(lit ? 0.9 : 0))
                                    .background(Capsule().fill(.white.opacity(lit ? 0 : 0.18))) }
                        }
                        Text(line).font(.system(size: 12)).foregroundStyle(.white.opacity(0.62)).lineLimit(1).minimumScaleFactor(0.75)
                            .contentTransition(.numericText()).animation(.easeOut(duration: 0.25), value: line)
                    }
                    Spacer(minLength: 4)
                    sign.frame(width: 20, height: 20)
                }
                .foregroundStyle(.white)
                .padding(.leading, 13)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(Felt(changed: pressed))
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityAction(named: "החלפת מנוע התרגום", makers)
            Button { Haptics.tick(); makers() } label: {
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.65)).frame(width: 36).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("החלפת מנוע התרגום")
        }
        .frame(height: 56)
        .background { shape.fill(.black.opacity(0.35)); shape.fill(maker.colors[0].opacity(lit ? 0.09 : 0)) }
        .overlay { edge }
        .scaleEffect(down ? 0.97 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.7), value: down)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .animation(.easeInOut(duration: 0.35), value: maker)
        .animation(.easeInOut(duration: 0.35), value: on)
        .animation(still ? nil : .spring(response: 0.5, dampingFraction: 0.7), value: lit)
        .onAppear {
            model.askApple()
            guard !still, !works else { return }
            withAnimation(.easeInOut(duration: 1.1).delay(0.2)) { sweep = 1.4 }
        }
        .onDisappear { wait?.cancel() }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 16, style: .continuous) }

    /// White when it is only offered, in colors when it is in use, and turning only while it is made.
    @ViewBuilder private var edge: some View {
        ZStack {
            if works, !still {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { t in
                    ring(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) * 60)
                }
            } else {
                shape.strokeBorder(.white.opacity(0.28), lineWidth: 1).opacity(lit ? 0 : 1)
                ring(0).opacity(lit ? 1 : 0)
                    .shadow(color: maker.colors[0].opacity(on ? 0.55 : 0), radius: on ? 6 : 0)
            }
            // Once, when the list opens.
            shape.strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                .mask { LinearGradient(stops: [.init(color: .clear, location: max(0, min(1, sweep - 0.25))), .init(color: .white, location: max(0, min(1, sweep))), .init(color: .clear, location: max(0, min(1, sweep + 0.25)))], startPoint: .trailing, endPoint: .leading) }
                .opacity(sweep > -0.3 && sweep < 1.3 ? 1 : 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The colors stand around the row as they stand in the logo itself. They are laid on a square and pressed to its shape, so every color gets its share of the long sides.
    private func ring(_ turn: Double) -> some View {
        GeometryReader { g in
            Rectangle().fill(AngularGradient(stops: maker.ring, center: .center, angle: .degrees(turn)))
                .frame(width: g.size.width, height: g.size.width)
                .scaleEffect(x: 1, y: g.size.height / max(1, g.size.width))
                .frame(width: g.size.width, height: g.size.height)
        }
        .mask { shape.strokeBorder(.white, lineWidth: 1.6) }
    }

    /// The check is there only when the words are ready and on the screen.
    @ViewBuilder private var sign: some View {
        switch making {
        case .idle: Color.clear
        case .preparing: ProgressView().controlSize(.small).tint(.white)
        case .working(let p):
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 2.2)
                Circle().trim(from: 0, to: max(0.03, p)).stroke(.white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round)).rotationEffect(.degrees(-90)).animation(.easeOut(duration: 0.4), value: p)
            }
            .frame(width: 17, height: 17)
            .environment(\.layoutDirection, .leftToRight)       // else it starts from below
        case .ready: if on { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).transition(.scale.combined(with: .opacity)) } else { Color.clear }
        case .failed: Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .bold))
        }
    }

    private func pressed(_ on: Bool) {
        down = on
        wait?.cancel()
        guard on else { return }
        held = false
        wait = Task {
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
            held = true
            Buzz.shared.play(.press)
            makers()
        }
    }
    private struct Felt: ButtonStyle {
        let changed: (Bool) -> Void
        func makeBody(configuration: Configuration) -> some View { configuration.label.onChange(of: configuration.isPressed) { _, p in changed(p) } }
    }
}

extension Maker {
    /// From the right side and on with the clock. Gemini: blue on the right, green below, yellow and orange on the left, red above.
    var ring: [Gradient.Stop] {
        guard self == .gemini else { return (colors + [colors[0]]).enumerated().map { .init(color: $0.element, location: Double($0.offset) / 4) } }
        let blue = Color(red: 0.25, green: 0.53, blue: 1)
        return [.init(color: blue, location: 0), .init(color: blue, location: 0.09), .init(color: Color(red: 0.16, green: 0.72, blue: 0.38), location: 0.25), .init(color: Color(red: 0.98, green: 0.80, blue: 0.14), location: 0.44),
                .init(color: Color(red: 1, green: 0.58, blue: 0.16), location: 0.57), .init(color: Color(red: 0.95, green: 0.27, blue: 0.24), location: 0.73), .init(color: Color(red: 0.62, green: 0.42, blue: 0.86), location: 0.87), .init(color: blue, location: 0.94), .init(color: blue, location: 1)]
    }
    /// The first three are the main ones.
    var colors: [Color] {
        self == .gemini ? [Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.61, green: 0.45, blue: 0.80), Color(red: 0.85, green: 0.40, blue: 0.55), Color(red: 0.36, green: 0.78, blue: 0.96)]
            : [Color(red: 0.04, green: 0.52, blue: 1), Color(red: 0.25, green: 0.68, blue: 0.98), Color(red: 0.39, green: 0.84, blue: 1), Color(red: 0.2, green: 0.6, blue: 1)]
    }
}

/// A small card over the list: who translates.
struct MakerMenu: View {
    @ObservedObject var model: PlayerModel
    let close: () -> Void
    @AppStorage(Prefs.makerKey) private var usual = Maker.gemini
    @ObservedObject private var gemini = Gemini.shared

    private func possible(_ m: Maker) -> Bool { m == .gemini ? gemini.on : model.appleWorks != false }
    private func about(_ m: Maker) -> String {
        if m == .gemini, !gemini.on { return "צריך מפתח: הגדרות ← תרגום כתוביות" }
        if m == .apple, model.appleWorks == false { return "לא זמין לעברית באייפון הזה" }
        if model.making(m) == .ready { return "כבר מוכן, עובר מיד" }
        return m.about
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Maker.allCases) { m in
                Button {
                    Haptics.click()
                    model.use(m)
                    close()
                } label: {
                    HStack(spacing: 11) {
                        Image(model.lit(m) ? m.icon : m.plain).resizable().scaledToFit().frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.name).font(.system(size: 15, weight: .semibold))
                            Text(about(m)).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        Spacer(minLength: 0)
                        if model.maker == m { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)) }
                    }
                    .foregroundStyle(.white).padding(.horizontal, 15).frame(height: 52).contentShape(Rectangle())
                }
                .buttonStyle(TileStyle())
                .disabled(!possible(m))
                .opacity(possible(m) ? 1 : 0.45)
                .accessibilityAddTraits(model.maker == m ? .isSelected : [])
            }
            Rectangle().fill(.white.opacity(0.14)).frame(height: 0.7).padding(.horizontal, 15).padding(.vertical, 3)
            Button { Haptics.tick(); usual = model.maker } label: {
                HStack(spacing: 9) {
                    Image(systemName: usual == model.maker ? "checkmark.circle.fill" : "circle").font(.system(size: 16))
                    Text(usual == model.maker ? "ברירת המחדל" : "הגדר כברירת מחדל").font(.system(size: 13.5, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white.opacity(0.9)).padding(.horizontal, 17).frame(height: 42).contentShape(Rectangle())
            }
            .buttonStyle(TileStyle())
        }
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.1).opacity(0.72)))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.7).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.5), radius: 18, y: 6)
    }
}
