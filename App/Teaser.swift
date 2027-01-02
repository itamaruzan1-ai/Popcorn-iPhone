import SwiftUI
import WebKit

/// Which service a title belongs to, for the mark in the corner of its picture. Nothing when it has none of ours.
@MainActor
enum Service {
    private static var known: [String: String] = [:]
    private static let networks: [Int: String] = [213: "netflix", 2739: "disney", 49: "hbo", 3186: "hbo", 2552: "apple", 1024: "prime", 4330: "paramount", 453: "hulu", 88: "hulu",
                                                  6219: "mgm", 922: "mgm", 3353: "peacock"]
    private static let offers: [Int: String] = [8: "netflix", 1796: "netflix", 350: "apple", 1899: "hbo", 337: "disney", 9: "prime", 34: "mgm", 2303: "paramount", 2616: "paramount", 15: "hulu", 386: "peacock", 387: "peacock"]

    static func of(_ m: MediaMatch) async -> String? {
        if let k = known[m.id] { return k.isEmpty ? nil : k }
        guard let id = m.tmdb, let d = await TMDB.get("/\(m.type == "series" ? "tv" : "movie")/\(id)?append_to_response=watch/providers") else { return nil }
        var found = (d["networks"] as? [[String: Any]] ?? []).compactMap { ($0["id"] as? Int).flatMap { networks[$0] } }.first
        if found == nil, let all = (d["watch/providers"] as? [String: Any])?["results"] as? [String: Any] {
            for c in ["US", "IL"] where found == nil {
                found = ((all[c] as? [String: Any])?["flatrate"] as? [[String: Any]] ?? []).compactMap { ($0["provider_id"] as? Int).flatMap { offers[$0] } }.first
            }
        }
        known[m.id] = found ?? ""
        return found
    }
}

/// Stands in the corner for a few seconds and leaves.
struct ServiceMark: View {
    let match: MediaMatch
    @ObservedObject private var marks = HubMarks.shared
    @State private var hub: String?
    @State private var on = false

    var body: some View {
        ZStack {
            if on, let hub {
                Group {
                    if let i = marks.images[hub] {
                        Image(uiImage: i).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 92, maxHeight: 26, alignment: .topLeading)
                    } else if let h = Hub.find(hub) {
                        Text(Taste.ltr(h.title)).font(.system(size: 16, weight: .heavy)).foregroundStyle(.white)
                    }
                }
                .shadow(color: .black.opacity(0.7), radius: 5)
                .transition(.opacity)
                .accessibilityLabel(Hub.find(hub)?.title ?? "")
            }
        }
        .allowsHitTesting(false)
        .task(id: match.id) {
            on = false
            hub = await Service.of(match)
            guard hub != nil, !Task.isCancelled else { return }
            await marks.load()
            withAnimation(.easeOut(duration: 0.4)) { on = true }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.7)) { on = false }
        }
    }
}

/// A trailer that plays by itself inside a picture, quiet until it is asked to speak.
struct TeaserVideo: UIViewRepresentable {
    enum News { case plays, time(Double, Double), ended, refused }
    let trailer: Trailer
    let muted: Bool
    let paused: Bool
    let tell: (News) -> Void

    final class Ears: NSObject, WKScriptMessageHandler {
        var tell: (News) -> Void = { _ in }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let b = m.body as? [String: Any], let what = b["w"] as? String else { return }
            switch what {
            case "plays": tell(.plays)
            case "ended": tell(.ended)
            case "bad": tell(.refused)
            default: tell(.time(b["t"] as? Double ?? 0, b["d"] as? Double ?? 0))
            }
        }
    }

    private static let eyes = """
    (function(){if(window.pop)return;window.pop=1;window.quiet=true;window.rest=false;var on=false,done=false,n=0,bad=false;
    function say(o){window.webkit.messageHandlers.app.postMessage(o)}
    setInterval(function(){if(bad)return;var e=document.querySelector('.ytp-error');if(e&&e.offsetHeight>0){bad=true;say({w:'bad'});return}
    var v=document.querySelector('video');if(!v)return;n++;if(v.muted!=window.quiet)v.muted=window.quiet;
    if(v.ended){if(!done){done=true;say({w:'ended'})}return}
    if(window.rest){if(!v.paused)v.pause();return}
    if(v.paused&&n%3==1){v.play().catch(function(){})}
    if(v.currentTime>0.1){if(!on){on=true;say({w:'plays'})}say({w:'time',t:v.currentTime,d:isFinite(v.duration)?v.duration:0})}},300)})()
    """

    func makeCoordinator() -> Ears { Ears() }

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = false
        c.mediaTypesRequiringUserActionForPlayback = []
        context.coordinator.tell = tell
        c.userContentController.add(context.coordinator, name: "app")
        c.userContentController.addUserScript(WKUserScript(source: Self.eyes, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        c.userContentController.addUserScript(TrailerWords.script(!trailer.hebrew))
        let w = WKWebView(frame: .zero, configuration: c)
        w.isOpaque = false
        w.backgroundColor = .black
        w.scrollView.isScrollEnabled = false
        w.isUserInteractionEnabled = false
        let words = trailer.hebrew ? "" : "&cc_lang_pref=he&cc_load_policy=1"
        if let u = URL(string: "https://www.youtube.com/embed/\(trailer.id)?playsinline=1&autoplay=1&mute=1&controls=0&rel=0&fs=0&disablekb=1&iv_load_policy=3&hl=he\(words)") {
            var r = URLRequest(url: u)
            r.setValue("https://com.gabriel.popcorn", forHTTPHeaderField: "Referer")      // as in the trailer's own page
            w.load(r)
        }
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        context.coordinator.tell = tell
        w.evaluateJavaScript("window.quiet=\(muted);window.rest=\(paused);0", completionHandler: nil)
    }

    static func dismantleUIView(_ w: WKWebView, coordinator: Ears) {
        coordinator.tell = { _ in }
        w.configuration.userContentController.removeScriptMessageHandler(forName: "app")
        w.stopLoading()
        w.loadHTMLString("", baseURL: nil)
    }
}

/// Whether trailers speak. Every start of the app is quiet again.
@MainActor
final class TeaserVoice: ObservableObject {
    static let shared = TeaserVoice()
    @Published var on = false
}

/// The wide picture of a title, and after a moment its trailer in the same place.
struct TeaserStage: View {
    static let key = "homeTrailers"

    let match: MediaMatch
    var picture: URL?
    let live: Bool                          // on the screen, and nothing lies over it
    var logo = true                         // its name over the picture, until the trailer starts
    var wait = 1.3
    var quiet = false                       // in a preview: never a sound, and nothing to press
    var ended: () -> Void = {}

    @ObservedObject private var voice = TeaserVoice.shared
    @AppStorage(TeaserStage.key) private var wanted = true
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var center = PlayerCenter.shared
    @State private var trailer: Trailer?
    @State private var plays = false
    @State private var left = 0
    @State private var art: UIImage?
    @State private var seen: String?                // it ended, or wasn't given: the picture stays

    private var rests: Bool { quiet ? !live : !live || phase != .active || center.request != nil || center.settings }

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let trailer, let of, of == match.id, seen != of {
                    TeaserVideo(trailer: trailer, muted: quiet || !voice.on, paused: rests) { hear($0, of) }
                        .id(trailer.id)
                }
            }
            .overlay {
                Color(white: 0.1)
                    .overlay { Poster(url: picture ?? match.poster, points: picture == nil ? 0 : 500).blur(radius: picture == nil ? 22 : 0, opaque: true) }
                    .overlay(alignment: .bottom) { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).frame(height: 110) }
                    .overlay(alignment: .bottomLeading) {
                        if logo {
                            Group {
                                if let art { Image(uiImage: art).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: Pad.size(170), maxHeight: Pad.size(64), alignment: .bottomLeading) }
                                else { Text(match.title).font(.system(size: 24, weight: .heavy)).foregroundStyle(.white).lineLimit(2) }
                            }
                            .padding(16)
                        }
                    }
                    .clipped()
                    .opacity(plays && of == match.id ? 0 : 1)
            }
            .clipped()
            .overlay(alignment: .topLeading) { ServiceMark(match: match).padding(14) }
            .overlay(alignment: .bottomTrailing) { if plays, !quiet, of == match.id { keys.transition(.opacity) } }
            .contentShape(Rectangle())
            .task(id: match.id) {
                art = nil
                let i = await TitleLogo.image(for: match)
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { art = i } }
            }
            .task(id: "\(match.id)|\(live)|\(wanted)") {
                if trailer != nil, !live { return }             // it only rests, and goes on from there
                if trailer == nil || seenOther { trailer = nil; plays = false; left = 0 }
                guard live, wanted, trailer == nil, seen != match.id, let id = match.tmdb else { return }
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let t = await Trailer.find(kind: match.type == "series" ? "tv" : "movie", id: id)
                guard !Task.isCancelled else { return }
                of = match.id
                trailer = t
            }
    }

    @State private var of: String?                  // whose trailer it is
    private var seenOther: Bool { of != match.id }

    private func hear(_ n: TeaserVideo.News, _ id: String) {
        guard id == match.id else { return }
        switch n {
        case .plays: withAnimation(.easeInOut(duration: 0.6)) { plays = true }
        case .time(let t, let all):
            let n = all > 0 ? max(0, Int(all - t)) : 0
            if n != left { left = n }
        case .ended, .refused:
            seen = id
            withAnimation(.easeInOut(duration: 0.5)) { plays = false }
            if case .ended = n { ended() }
        }
    }

    private var keys: some View {
        VStack(spacing: 8) {
            Button { Haptics.tick(); voice.on.toggle() } label: {
                Image(systemName: voice.on ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(Circle().fill(.black.opacity(0.55)))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.on ? "השתקת הטריילר" : "הפעלת קול בטריילר")
            if left > 0 {
                Text(String(format: "%d:%02d", left / 60, left % 60)).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 9).frame(height: 24).background(Capsule().fill(.black.opacity(0.5)))
                    .accessibilityHidden(true)
            }
        }
        .padding(8)
    }
}
