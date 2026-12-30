import SwiftUI
import UIKit

enum Theme {
    static let bg = Color.black
    /// Measured on Apple's remote: 28,28,30.
    static let button = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
    static let surface = button
    static let buttonPressed = Color(white: 0.30)
    static let glyph = Color.white.opacity(0.92)
}

extension View {
    /// A drop of clear glass, or a full color when it is on.
    @ViewBuilder
    func clearGlass<S: Shape>(_ shape: S, lit: Color? = nil) -> some View {
        if let lit {
            background(shape.fill(lit))
        } else if #available(iOS 26.0, *), Store.shared.liquidGlass {
            glassEffect(.regular, in: shape)
        } else {
            background(shape.fill(Color.white.opacity(0.12)))
        }
    }
}

extension View {
    /// Liquid Glass on iOS 26 and up; a flat fill on older systems or when it is turned off.
    /// The press effect stays ours, so keys react at once.
    @ViewBuilder
    func glassKey<S: Shape>(_ shape: S, pressed: Bool = false) -> some View {
        if #available(iOS 26.0, *), Store.shared.liquidGlass {
            self.glassEffect(.regular.tint(pressed ? Color.white.opacity(0.2) : Theme.button.opacity(0.6)), in: shape)
        } else {
            self.background(shape.fill(pressed ? Theme.buttonPressed : Theme.button))
        }
    }
}

/// The iPad: the same pages with larger pictures and as many in a row as there is room for.
enum Pad {
    static let on = MainActor.assumeIsolated { UIDevice.current.userInterfaceIdiom == .pad }
    static func size(_ v: CGFloat) -> CGFloat { on ? (v * 1.35).rounded() : v }
    static func columns(_ spacing: CGFloat) -> [GridItem] {
        on ? [GridItem(.adaptive(minimum: 148, maximum: 220), spacing: spacing * 1.35)] : Array(repeating: GridItem(.flexible(), spacing: spacing), count: 3)
    }
}

enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let heavy = UIImpactFeedbackGenerator(style: .medium)
    private static let select = UISelectionFeedbackGenerator()
    private static let soft = UIImpactFeedbackGenerator(style: .soft)

    private static var on: Bool { Store.shared.haptics }
    static func tap() { if on { light.impactOccurred() } }
    static func tick() { if on { select.selectionChanged() } }
    static func strong() { if on { heavy.impactOccurred() } }
    static func pop(_ strength: Double) { if on { soft.impactOccurred(intensity: strength) } }
    static func click() { if on { rigid.impactOccurred(intensity: 0.7) } }
}

struct Poster: View {
    let url: URL?
    /// How wide it is shown. The picture is fetched sharp enough for that on this screen, whatever size the address names.
    var points: CGFloat = 0

    @State private var loaded: (url: URL, image: UIImage)?

    private static let sizes = [185, 342, 500, 780]
    static func sized(_ url: URL?, _ size: Int) -> URL? {
        url.flatMap { URL(string: $0.absoluteString.replacingOccurrences(of: "/w\\d+/", with: "/w\(size)/", options: .regularExpression)) }
    }
    private func sized(_ size: Int) -> URL? { Self.sized(url, size) }
    /// The very picture that a poster of this width will ask for.
    @MainActor static func address(_ url: URL?, _ points: CGFloat) -> URL? {
        guard let url, url.absoluteString.contains("image.tmdb.org/t/p/w") else { return url }
        let need = points * UIScreen.main.scale
        return sized(url, sizes.first { CGFloat($0) >= need * 0.95 } ?? 780)
    }
    private var needed: Int? {
        guard points > 0, let url, url.absoluteString.contains("image.tmdb.org/t/p/w") else { return nil }
        let need = points * UIScreen.main.scale
        return Self.sizes.first { CGFloat($0) >= need * 0.95 } ?? 780
    }
    private var sharp: URL? { needed.flatMap(sized) ?? url }

    /// What can be drawn right now: the picture itself, or a larger one that was shown elsewhere.
    private var ready: UIImage? {
        if let l = loaded, l.url == sharp { return l.image }
        if let i = Pictures.shared.ready(sharp) { return i }
        if let n = needed {
            for s in Self.sizes where s > n { if let i = Pictures.shared.ready(sized(s)) { return i } }
        }
        return loaded?.image            // the previous one stays until the new one is here
    }

    var body: some View {
        ZStack {
            if let ready {
                Image(uiImage: ready).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
            } else {
                Color(white: 0.15)
                Image(systemName: "film").foregroundStyle(.white.opacity(0.3))
            }
        }
        .task(id: sharp) {
            guard let target = sharp, loaded?.url != target else { return }
            // The net may be gone for a moment. As long as it is on the page, it is asked for again.
            var found = await Pictures.shared.load(target), wait = 1.0
            while found == nil, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if Task.isCancelled { return }
                wait = min(12, wait * 1.8)
                found = await Pictures.shared.load(target)
            }
            guard let i = found, !Task.isCancelled else { return }
            if ready == nil { withAnimation(.easeOut(duration: 0.2)) { loaded = (target, i) } } else { loaded = (target, i) }
        }
    }
}

struct TileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct CardButton: View {
    let title: String
    var primary = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.click()
            action()
        } label: {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(primary ? Color.black : .white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(Capsule().fill(primary ? Color.white : Color.white.opacity(0.1)))
        }
        .buttonStyle(TileStyle())
    }
}

extension View {
    /// iOS 26 blurs list content near bars; here that covered the results.
    @ViewBuilder
    func sharpScrollEdges() -> some View {
        if #available(iOS 26.0, *) { self.scrollEdgeEffectHidden(true, for: .all) } else { self }
    }
}
