import SwiftUI

/// The shelves that only this genre has, the same as on the TV.
enum GenreShelves {
    private static let all: [String: [String: [[String]]]] = {
        guard let u = Bundle.main.url(forResource: "genre-shelves", withExtension: "json"), let d = try? Data(contentsOf: u) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: [[String]]]].self, from: d)) ?? [:]
    }()

    static func own(_ f: WatchFilter, _ kind: WatchKind) -> [(title: String, query: String)] {
        (all[f.rawValue]?[kind.tmdb] ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
    }
}

extension WatchFilter {
    /// The light that lies over its page, far from bright.
    var mood: Color {
        let rgb: Int
        switch self {
        case .all: rgb = 0x000000
        case .israeli: rgb = 0x1F5FD0
        case .dubbed: rgb = 0xE08A1E
        case .comedy: rgb = 0xE0A11E
        case .horror: rgb = 0xB3121D
        case .action: rgb = 0xE0561B
        case .thriller: rgb = 0x1E7F8C
        case .crime: rgb = 0x5A6B85
        case .romance: rgb = 0xD13A78
        case .scifi: rgb = 0x3A5BE0
        case .animation: rgb = 0x1FA37A
        case .anime: rgb = 0xC2417F
        case .family: rgb = 0x3FA34D
        case .drama: rgb = 0x8A5A3C
        case .adventure: rgb = 0xB8862B
        case .war: rgb = 0x6E7A3A
        case .documentary: rgb = 0x2F8F9E
        case .fresh: rgb = 0x7A3FD6
        case .classic: rgb = 0xA67C45
        case .short: rgb = 0x4D7BD1
        }
        return Color(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    /// "Number 1 in horror".
    var within: String {
        switch self {
        case .all: return "היום"
        case .israeli: return "בישראל"
        default: return "ב\(title)"
        }
    }
}

/// The light of a genre: from the corner at the top, and a breath of it from below.
struct MoodLight: View {
    static let key = "genreMood"
    let color: Color

    var body: some View {
        GeometryReader { g in
            let w = max(g.size.width, g.size.height * 0.7)
            ZStack {
                RadialGradient(stops: [.init(color: color.opacity(0.42), location: 0), .init(color: color.opacity(0.24), location: 0.4), .init(color: color.opacity(0.08), location: 0.7), .init(color: .clear, location: 1)],
                               center: UnitPoint(x: 0.86, y: -0.05), startRadius: 0, endRadius: w * 0.85)
                RadialGradient(stops: [.init(color: color.opacity(0.22), location: 0), .init(color: color.opacity(0.07), location: 0.55), .init(color: .clear, location: 1)],
                               center: UnitPoint(x: 0.08, y: 1.1), startRadius: 0, endRadius: w * 0.6)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
