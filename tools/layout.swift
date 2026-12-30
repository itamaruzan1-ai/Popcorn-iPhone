// Checks that a wide picture at the top of a page can't stretch the page. Run on a Mac: swift tools/layout.swift
import AppKit
import SwiftUI

@MainActor var widths: [String: CGFloat] = [:]
struct Picture: View {      // as Poster: fills whatever it is given
    let size: CGSize
    var body: some View {
        ZStack { Image(nsImage: NSImage(size: size, flipped: false) { NSColor.red.setFill(); $0.fill(); return true }).resizable().aspectRatio(contentMode: .fill) }
    }
}
struct Page<Hero: View>: View {
    let name: String
    let fixed: Bool
    @ViewBuilder let hero: Hero
    @ViewBuilder private var column: some View {
        VStack(alignment: .leading) {
            hero
            Text(String(repeating: "מילים ", count: 60)).padding(.horizontal, 20)
        }
    }
    var body: some View {
        ScrollView {
            Group { if fixed { column.containerRelativeFrame(.horizontal, alignment: .leading) } else { column } }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths[name] = $0 }
        }
    }
}
@MainActor func measure(_ screen: CGFloat, _ v: some View) {
    let h = NSHostingView(rootView: v.frame(width: screen, height: 900))
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: screen, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
    w.contentView = h
    h.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
}
MainActor.assumeIsolated {
    _ = NSApplication.shared
    var bad = false
    for (screen, height) in [(375.0, 306.0), (393, 306), (430, 306), (820, 500), (1194, 500)] as [(CGFloat, CGFloat)] {
        for (shape, size) in [("wide", CGSize(width: 1600, height: 900)), ("poster", CGSize(width: 600, height: 900)), ("banner", CGSize(width: 3000, height: 700))] {
            let id = "\(Int(screen)) \(shape)"
            measure(screen, Page(name: id + " before", fixed: false) { Picture(size: size).frame(maxWidth: .infinity).frame(height: height).clipped() })
            measure(screen, Page(name: id + " now", fixed: true) { Color.clear.frame(height: height).overlay { Picture(size: size) }.clipped() })
            measure(screen, Page(name: id + " source", fixed: false) { Color.clear.frame(height: height).overlay { Picture(size: size) }.clipped() })
            let b = widths[id + " before"] ?? -1, n = widths[id + " now"] ?? -1, s = widths[id + " source"] ?? -1
            print("LAYOUT \(id): before \(b), now \(n), without the outer frame \(s)")
            if n != screen || s != screen { bad = true }
        }
    }
    if bad { print("error: the page is not as wide as the screen"); exit(1) }
}
