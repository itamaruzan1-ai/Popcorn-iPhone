import SwiftUI
import UIKit

/// Where a title goes: to Nuvio on this phone, or to the TV through the remote app.
@MainActor
final class Handoff: ObservableObject {
    static let shared = Handoff()

    struct Problem: Identifiable {
        var id: String { title }
        let title: String
        let text: String
    }
    @Published var problem: Problem?

    /// The backup. Nuvio on the phone opens the page of a title, also when an episode was chosen.
    func toPhone(_ m: MediaMatch, episode: Episode? = nil) {
        guard let url = URL(string: m.nuvioLink) else { return }
        go(url, m, episode, .init(title: "Nuvio לא נפתח", text: "צריך שהאפליקציה Nuvio תהיה מותקנת באייפון."))
    }

    /// The remote starts it on the TV, the very episode too.
    /// `at`: from which moment, in seconds. `done` is told whether the remote opened.
    func toTV(_ m: MediaMatch, episode: Episode? = nil, at: Double = 0, source: Source? = nil, words: OuterSubtitle? = nil, delay: Double = 0, done: ((Bool) -> Void)? = nil) {
        guard TVLink.shared.paired else { return throughRemote(m, episode: episode, at: at, done: done) }
        Haptics.strong()
        Task {
            do {
                // Straight to Popcorn on the TV.
                try await TVLink.shared.play(m, episode: episode, at: at > 20 ? at : nil, source: source?.isLocal == true ? nil : source, words: words, delay: delay)
                RecentTitles.shared.add(m)
                if let e = episode, let id = m.tmdb { Episodes.remember(show: id, season: e.season, number: e.number) }
                done?(true)
            } catch TVLink.Trouble.silent, TVLink.Trouble.closed {
                // It sleeps, or Popcorn isn't open there: the remote wakes it.
                throughRemote(m, episode: episode, at: at, done: done)
            } catch {
                done?(false)
                if done == nil { problem = .init(title: "לא עבר לטלוויזיה", text: error.localizedDescription) }
            }
        }
    }

    private func throughRemote(_ m: MediaMatch, episode: Episode?, at: Double, done: ((Bool) -> Void)?) {
        guard let id = m.tmdb else { done?(false); return }
        var c = URLComponents()
        c.scheme = "gabrielshalat"          // "tvremote" opens Apple's own remote
        c.host = "play"
        c.path = "/\(m.type)/\(id)"
        var q = [URLQueryItem(name: "t", value: m.title)]
        if let y = m.year { q.append(.init(name: "y", value: y)) }
        if let p = m.poster?.lastPathComponent { q.append(.init(name: "p", value: "/" + p)) }
        if let e = episode {
            q.append(.init(name: "s", value: String(e.season)))
            q.append(.init(name: "e", value: String(e.number)))
        }
        if at > 20 { q.append(.init(name: "at", value: String(Int(at)))) }
        if TVLink.shared.paired { q.append(.init(name: "app", value: "popcorn")) }
        c.queryItems = q
        guard let url = c.url else { return }
        go(url, m, episode, .init(title: "השלט לא נפתח", text: "ההפעלה בטלוויזיה עוברת דרך האפליקציה \"שלט\", בגרסה האחרונה שלה."), done)
    }

    private func go(_ url: URL, _ m: MediaMatch, _ e: Episode?, _ trouble: Problem, _ done: ((Bool) -> Void)? = nil) {
        Haptics.strong()
        UIApplication.shared.open(url, options: [:]) { ok in
            Task { @MainActor in
                done?(ok)
                guard ok else {
                    if done == nil { self.problem = trouble }
                    return
                }
                if let e, let id = m.tmdb { Episodes.remember(show: id, season: e.season, number: e.number) }
                RecentTitles.shared.add(m)
            }
        }
    }
}

extension View {
    func handoffAlert() -> some View { modifier(HandoffAlert()) }
}

private struct HandoffAlert: ViewModifier {
    @ObservedObject private var handoff = Handoff.shared
    func body(content: Content) -> some View {
        content.alert(handoff.problem?.title ?? "", isPresented: Binding(get: { handoff.problem != nil }, set: { if !$0 { handoff.problem = nil } })) {
            Button("סגירה", role: .cancel) {}
        } message: {
            Text(handoff.problem?.text ?? "")
        }
    }
}

/// What the pages call to start a title.
@MainActor
final class PlayFlow: ObservableObject {
    let showing: MediaMatch? = nil          // nothing covers the page here

    func ask(_ m: MediaMatch, episode: Episode? = nil, always: Bool = false) { PlayerCenter.shared.play(m, episode: episode) }
}

/// The white main key. A tap plays; held, gold fills it, and with a knock the list of the sources comes up. Let go early and nothing happens.
struct PlayKey<Label: View>: View {
    let match: MediaMatch
    let play: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var opened = Date.distantPast         // when a long press brought up the list
    @State private var fill: CGFloat = 0
    @State private var popped = false
    @State private var wait: Task<Void, Never>?

    var body: some View {
        Button {
            // The finger that is lifted after a long press is not a tap. Everything else is, also a slow one.
            guard Date().timeIntervalSince(opened) > 1, PlayerCenter.shared.request == nil else { return }
            wait?.cancel()
            play()
        } label: {
            label()
                .overlay {
                    GeometryReader { g in
                        Rectangle().fill(Color(red: 0.96, green: 0.78, blue: 0.33).opacity(0.55)).frame(width: g.size.width * fill)
                    }
                    .clipShape(Capsule())
                    .allowsHitTesting(false)
                }
                .scaleEffect(popped ? 1.07 : 1)
        }
        .buttonStyle(Pressed(changed: pressed))
        .accessibilityAction(named: "בחירת מקור") { PlayerCenter.shared.play(match, choose: true) }
        .onDisappear { wait?.cancel() }
    }

    private func pressed(_ down: Bool) {
        wait?.cancel()
        guard down else {
            withAnimation(.easeOut(duration: 0.2)) { fill = 0; popped = false }
            return
        }
        wait = Task {
            // A plain tap shows nothing.
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            Haptics.tick()
            withAnimation(.easeInOut(duration: 0.4)) { fill = 1 }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            // From here on it opens, also when the finger leaves.
            opened = Date()
            Buzz.shared.play(.firm)
            withAnimation(.spring(response: 0.22, dampingFraction: 0.45)) { popped = true }
            let m = match
            Task {
                try? await Task.sleep(nanoseconds: 160_000_000)
                PlayerCenter.shared.play(m, choose: true)
                withAnimation(.easeOut(duration: 0.3)) { fill = 0; popped = false }
            }
        }
    }

    private struct Pressed: ButtonStyle {
        let changed: (Bool) -> Void
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
                .onChange(of: configuration.isPressed) { _, p in changed(p) }
        }
    }
}

/// The backup, and the ways that are asked for less often.
struct MoreKey: View {
    let match: MediaMatch
    let size: CGFloat
    @ObservedObject private var rules = RuleBook.shared
    @ObservedObject private var watched = Watched.shared
    @ObservedObject private var favorites = Favorites.shared

    /// What stopped in the middle, the film or the last episode, can also begin again.
    private var last: Episode? { match.type == "series" ? match.tmdb.flatMap { Episodes.last(show: $0) } : nil }
    private var begun: Bool { (match.type != "series" || last != nil) && watched.spot(match, last) > 0 }

    var body: some View {
        Menu {
            if begun {
                Button { PlayerCenter.shared.play(match, episode: last, at: 0) } label: { Label("התחל מהתחלה", systemImage: "arrow.counterclockwise") }
            }
            Button { PlayerCenter.shared.play(match, choose: true) } label: { Label("בחירת מקור", systemImage: "list.bullet.rectangle") }
            if match.type == "series" || Downloads.shared[match, nil] == nil {
                Button { Downloads.shared.asks = .init(match: match, episode: nil) } label: { Label("הורדה לטלפון", systemImage: "arrow.down.to.line") }
            }
            Picker(selection: Binding(get: { rules[match] }, set: { rules[match] = $0 })) {
                ForEach(SourceRule.allCases, id: \.self) { Text($0.name).tag($0) }
            } label: { Label("מקור מועדף", systemImage: "star") }
            .pickerStyle(.menu)
            Button { Handoff.shared.toTV(match) } label: { Label("הפעלה בטלוויזיה", systemImage: "tv") }
            Button { Handoff.shared.toPhone(match) } label: { Label("פתיחה ב-Nuvio", systemImage: "arrow.up.forward.app") }
            Divider()
            LessKey(match: match)
            Button {
                Haptics.tick()
                favorites.toggle(match)
            } label: { Label(favorites.contains(match) ? "הסרה מהמועדפים" : "הוספה למועדפים", systemImage: favorites.contains(match) ? "star.slash" : "star.fill") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).frame(width: size, height: size).glassKey(Circle())
        }
        .accessibilityLabel("עוד דרכים להפעלה")
    }
}

/// The small key beside it.
struct TVKey: View {
    let match: MediaMatch
    let size: CGFloat
    @ObservedObject private var link = TVLink.shared

    private var phones: [Device] { link.others.filter { $0.kind != .tv } }
    private var label: some View {
        Image(systemName: "airplayvideo")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .glassKey(Circle())
    }

    var body: some View {
        if phones.isEmpty {
            Button { Handoff.shared.toTV(match) } label: { label }
                .buttonStyle(TileStyle())
                .accessibilityLabel("הפעלה בטלוויזיה")
        } else {
            Menu {
                Button { Handoff.shared.toTV(match) } label: { Label("הטלוויזיה", systemImage: "tv") }
                ForEach(phones) { d in Button { send(d) } label: { Label("\(d.title) · \(d.detail)", systemImage: d.icon) } }
            } label: { label }
            .accessibilityLabel("הפעלה במכשיר אחר")
        }
    }
    private func send(_ d: Device) {
        let e = match.type == "series" ? match.tmdb.flatMap { Episodes.last(show: $0) } : nil
        Task {
            do { try await link.play(match, episode: e, at: nil, on: d); Haptics.strong() }
            catch { Handoff.shared.problem = .init(title: "לא עבר ל\(d.title)", text: error.localizedDescription) }
        }
    }
}

private struct OpenTitleKey: EnvironmentKey { static let defaultValue: MediaMatch? = nil }
extension EnvironmentValues {
    /// The title whose page this is.
    var openTitle: MediaMatch? {
        get { self[OpenTitleKey.self] }
        set { self[OpenTitleKey.self] = newValue }
    }
}

/// Holding an episode.
struct EpisodeMenu: View {
    let match: MediaMatch
    let episode: Episode

    var body: some View {
        Button { PlayerCenter.shared.play(match, episode: episode, choose: true) } label: { Label("בחירת מקור", systemImage: "list.bullet.rectangle") }
        if let i = Downloads.shared[match, episode] {
            Button(role: .destructive) { Downloads.shared.remove(i.id) } label: { Label(i.state == .ready ? "מחיקה מהטלפון" : "ביטול ההורדה", systemImage: "trash") }
        } else {
            Button { Downloads.shared.asks = .init(match: match, episode: episode) } label: { Label("הורדה לטלפון", systemImage: "arrow.down.to.line") }
        }
        Button { Handoff.shared.toTV(match, episode: episode) } label: { Label("הפעלה בטלוויזיה", systemImage: "tv") }
    }
}
