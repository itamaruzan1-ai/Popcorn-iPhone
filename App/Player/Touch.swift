import SwiftUI
import UIKit

/// Over a moving picture SwiftUI's own buttons didn't get their touches: the page of gestures under them took them.
/// So everything that is touched in the player is a real UIKit control.
private struct Press: UIViewRepresentable {
    @Binding var down: Bool
    let action: () -> Void

    final class Control: UIControl {
        var action: () -> Void = {}
        var changed: (Bool) -> Void = { _ in }
        override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { changed(isHighlighted) } } }
        @objc func tapped() { action() }
    }

    func makeUIView(context: Context) -> Control {
        let c = Control()
        c.backgroundColor = .clear
        c.isExclusiveTouch = true
        c.addTarget(c, action: #selector(Control.tapped), for: .touchUpInside)
        return c
    }

    func updateUIView(_ c: Control, context: Context) {
        c.action = action
        c.changed = { on in withAnimation(.easeOut(duration: 0.12)) { down = on } }
    }
}

private struct Pressable: ViewModifier {
    let name: String
    let action: () -> Void
    @State private var down = false

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(false)
            .scaleEffect(down ? 0.9 : 1)
            .overlay { Press(down: $down, action: act).padding(-4) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { act() }
    }

    private func act() {
        Haptics.click()
        action()
    }
}

extension View {
    func press(_ name: String, _ action: @escaping () -> Void) -> some View { modifier(Pressable(name: name, action: action)) }
}

/// A key that opens a small menu.
struct MenuKey: UIViewRepresentable {
    let name: String
    let options: [(title: String, on: Bool, pick: () -> Void)]

    func makeUIView(context: Context) -> UIButton {
        let b = UIButton(type: .custom)
        b.showsMenuAsPrimaryAction = true
        b.accessibilityLabel = name
        return b
    }

    func updateUIView(_ b: UIButton, context: Context) {
        b.menu = UIMenu(title: name, children: options.map { o in UIAction(title: o.title, state: o.on ? .on : .off) { _ in o.pick() } })
    }
}

/// The bar of time: a finger anywhere on it takes hold at once.
struct ScrubPad: UIViewRepresentable {
    let moved: (Double) -> Void             // 0 to 1
    let left: (Bool) -> Void                // true: let go; false: the phone took the touch away

    final class Control: UIControl {
        var moved: (Double) -> Void = { _ in }
        var left: (Bool) -> Void = { _ in }
        private func tell(_ t: UITouch) { moved(min(1, max(0, t.location(in: self).x / max(1, bounds.width)))) }
        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool { tell(touch); return true }
        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool { tell(touch); return true }
        override func endTracking(_ touch: UITouch?, with event: UIEvent?) { left(true) }
        override func cancelTracking(with event: UIEvent?) { left(false) }
    }

    func makeUIView(context: Context) -> Control { Control() }
    func updateUIView(_ c: Control, context: Context) {
        c.moved = moved
        c.left = left
    }
}

/// What the fingers do on the picture itself.
struct FingerPad: UIViewRepresentable {
    enum Move {
        case tap
        case twice(CGFloat)                 // where, 0 to 1 across
        case drag(from: CGPoint, by: CGPoint, first: Bool)
        case dropped
        case hold(Bool)
        case slide(CGFloat)                 // while it is held: how far to the side
        case pinch(Bool)                    // apart or together
    }
    let tell: (Move, CGSize) -> Void

    final class Pad: UIView, UIGestureRecognizerDelegate {
        var tell: (Move, CGSize) -> Void = { _, _ in }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isMultipleTouchEnabled = true
            let two = UITapGestureRecognizer(target: self, action: #selector(twice))
            two.numberOfTapsRequired = 2
            let one = UITapGestureRecognizer(target: self, action: #selector(once))
            one.require(toFail: two)
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
            hold.minimumPressDuration = 0.45
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
            [two, one, hold, pan, pinch].forEach(addGestureRecognizer)
        }
        required init?(coder: NSCoder) { nil }

        /// The very edges belong to the phone.
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g is UIPanGestureRecognizer else { return true }
            let y = g.location(in: self).y
            return y > 26 && y < bounds.height - 26
        }

        private var heldAt: CGFloat = 0
        @objc private func once() { tell(.tap, bounds.size) }
        @objc private func twice(_ g: UITapGestureRecognizer) { tell(.twice(g.location(in: self).x / max(1, bounds.width)), bounds.size) }
        @objc private func held(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:
                heldAt = g.location(in: self).x
                tell(.hold(true), bounds.size)
            case .changed: tell(.slide(g.location(in: self).x - heldAt), bounds.size)
            case .ended, .cancelled, .failed: tell(.hold(false), bounds.size)
            default: break
            }
        }
        @objc private func panned(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began, .changed:
                let by = g.translation(in: self), now = g.location(in: self)
                tell(.drag(from: CGPoint(x: now.x - by.x, y: now.y - by.y), by: by, first: g.state == .began), bounds.size)
            case .ended, .cancelled, .failed: tell(.dropped, bounds.size)
            default: break
            }
        }
        @objc private func pinched(_ g: UIPinchGestureRecognizer) { if g.state == .ended { tell(.pinch(g.scale > 1), bounds.size) } }
    }

    func makeUIView(context: Context) -> Pad { Pad(frame: .zero) }
    func updateUIView(_ v: Pad, context: Context) { v.tell = tell }
}
