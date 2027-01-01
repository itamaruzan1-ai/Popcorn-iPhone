import SwiftUI
import UIKit

/// The poster as a picture, so it can be turned and resized without loading again. Small first, then sharp.
@MainActor
final class PosterArt: ObservableObject {
    @Published private(set) var image: UIImage?

    func load(_ url: URL?) async {
        guard let url, image == nil else { return }
        // It was just seen on the page of the film: in whatever size that was, it is there from the first moment.
        let seen = [780, 500, 342, 185].lazy.compactMap { Pictures.shared.ready(Poster.sized(url, $0)) }.first ?? Pictures.shared.ready(url)
        image = seen
        if seen == nil, let i = await Pictures.shared.load(url) { image = i }
        if let big = Poster.sized(url, 780), big != url, let i = await Pictures.shared.load(big) { image = i }
    }
}

/// One plane of the popcorn world. Behind the poster: everything still in the air behind it and the heap,
/// and now and then a kernel that flies toward you. In front: only those that rest on its edge or fall past it.
struct PopcornLayer: View {
    let world: PopcornWorld
    let front: Bool
    let start: Date
    let stop: Date?
    let now: Date                   // redraws with every frame
    let origin: Double

    var body: some View {
        Canvas { ctx, size in
            let pictures = KernelArt.images.map { ctx.resolve(Image(uiImage: $0)) }
            for k in world.kernels where world.inFront(k) == front {
                var c = ctx
                c.translateBy(x: k.x, y: k.y)
                c.rotate(by: .radians(k.angle))
                c.scaleBy(x: k.scale, y: k.scale)
                c.draw(pictures[k.kind], in: KernelArt.small)
            }
            if !front { atGlass(ctx, size, KernelArt.largeImages.map { ctx.resolve(Image(uiImage: $0)) }) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func random(_ i: Int, _ salt: Double) -> Double {
        let seed = (start.timeIntervalSinceReferenceDate * 7.31).truncatingRemainder(dividingBy: 1) * 40
        let v = sin(Double(i) * 12.9898 + salt * 78.233 + seed) * 43758.5453
        return v - v.rounded(.down)
    }

    /// Now and then one flies toward you: out from behind any side of the poster, larger and softer, and gone.
    private func atGlass(_ ctx: GraphicsContext, _ size: CGSize, _ pictures: [GraphicsContext.ResolvedImage]) {
        let t = now.timeIntervalSince(start) - 0.35
        let last = stop.map { $0.timeIntervalSince(start) - 0.35 } ?? .infinity
        guard t > 0 else { return }
        let newest = Int(t / 1.35)
        for k in max(0, newest - 2)...newest {
            let launch = 0.45 + Double(k) * 1.35 + 0.95 * random(k, 24)
            let p = (t - launch) / (0.8 + 0.55 * random(k, 25))
            guard p > 0, p < 1, launch <= last else { continue }
            let near = 1 / (1 - (0.72 + 0.1 * random(k, 26)) * p)       // how close to the glass
            // Turns by an uneven step each time, so it goes everywhere without repeating a side.
            let angle = Double(k) * 2.4 + 6.28 * random(0, 20) + 1.5 * random(k, 21)
            let push = 0.85 + 0.5 * random(k, 22)
            var c = ctx
            let far = push * (near - 1)
            let x = Double(size.width) * (0.5 + 0.13 * cos(angle) * far)
            let y = origin + Double(size.height) * 0.08 * sin(angle) * far - 34 * sin(p * Double.pi)
            c.translateBy(x: x, y: y)
            c.rotate(by: .degrees((random(k, 23) - 0.5) * 600 * p))
            let scale = (0.45 + 0.3 * random(k, 27)) * near / 4
            c.scaleBy(x: scale, y: scale)
            c.opacity = min(1, p / 0.12) * min(1, (1 - p) / 0.1)
            if near > 2.5 { c.addFilter(.blur(radius: (near - 2.5) * 1.4)) }
            c.draw(pictures[k % KernelArt.count], in: KernelArt.large)
        }
    }
}

/// The four popped kernels of the "פופקורן" app. Kept in two sizes, so that hundreds of them stay cheap and sharp.
enum KernelArt {
    /// The usual size, and the one for kernels that come close; both around the point they are drawn at.
    static let small = CGRect(x: -20, y: -20, width: 40, height: 40)
    static let large = CGRect(x: -80, y: -80, width: 160, height: 160)
    static let count = 16

    static let largeImages: [UIImage] = (1...count).map { UIImage(named: "kernel\($0).png") ?? UIImage() }
    static let images: [UIImage] = largeImages.map { big in
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 46, height: 46), format: format).image { r in
            r.cgContext.interpolationQuality = .high
            big.draw(in: CGRect(x: 0, y: 0, width: 46, height: 46))
        }
    }
}
