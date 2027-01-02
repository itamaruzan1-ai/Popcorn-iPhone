import SwiftUI
import WebKit

struct Trailer: Identifiable, Equatable {
    let id: String          // YouTube key
    let hebrew: Bool

    /// Hebrew trailer first; otherwise the official one, with Hebrew captions when YouTube has them.
    static func find(kind: String, id: Int) async -> Trailer? {
        guard let j = await TMDB.get("/\(kind)/\(id)/videos?language=he-IL&include_video_language=he,en,null"),
              let all = j["results"] as? [[String: Any]] else { return nil }
        /// Marked as Hebrew, or its name says so: then the words are in the picture already.
        func inHebrew(_ v: [String: Any]) -> Bool {
            if (v["iso_639_1"] as? String) == "he" { return true }
            let name = v["name"] as? String ?? ""
            return name.contains("טריילר") || name.contains("מתורגם") || name.contains("תרגום")
        }
        func score(_ v: [String: Any]) -> Int {
            var s = 0
            if inHebrew(v) { s += 100 }
            switch v["type"] as? String {
            case "Trailer": s += 40
            case "Teaser": s += 20
            default: break
            }
            if (v["official"] as? Bool) == true { s += 5 }
            return s
        }
        let playable = all.filter { ($0["site"] as? String) == "YouTube" && score($0) >= 20 }
        guard let best = playable.max(by: { score($0) < score($1) }), let key = best["key"] as? String else { return nil }
        return Trailer(id: key, hebrew: inHebrew(best))
    }
}

struct TrailerSheet: View {
    let trailer: Trailer
    let title: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 16) {
            Text(title).font(.headline).lineLimit(1).padding(.top, 22)
            YouTubePlayer(key: trailer.id, words: !trailer.hebrew)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            HStack(spacing: 10) {
                CardButton(title: "סגירה", primary: true) { dismiss() }
                CardButton(title: "פתיחה ב-YouTube") {
                    if let u = URL(string: "https://www.youtube.com/watch?v=\(trailer.id)") { openURL(u) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .presentationDetents([.height(390)])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}

/// YouTube's own subtitles: none over a trailer whose Hebrew is in the picture already, and only Hebrew over any other.
enum TrailerWords {
    static func script(_ words: Bool) -> WKUserScript {
        WKUserScript(source: "window.popWords=\(words);" + eyes, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    private static let eyes = """
    (function(){if(window.popcc)return;window.popcc=1;var told=0,free=false;
    var s=document.createElement('style');s.textContent=window.popWords?'.ytp-caption-segment{background:transparent!important;color:#fff!important;font-weight:700!important;text-shadow:0 0 3px #000,0 0 3px #000,0 1px 3px #000!important}':'.caption-window,.ytp-caption-window-container{display:none!important}';
    (document.head||document.documentElement).appendChild(s);
    document.addEventListener('click',function(e){var b=e.target&&e.target.closest?e.target.closest('button,[role=button]'):null;if(!b)return;
    var n=(b.getAttribute('class')||'')+' '+(b.getAttribute('aria-label')||'');if(/subtitle|caption|closed-caption|כתוביות/i.test(n)){free=true;if(!window.popWords)s.remove()}},true);
    function talk(){var p=document.getElementById('movie_player');
    if(!window.popWords){var v=document.querySelector('video');if(v&&v.textTracks)for(var i=0;i<v.textTracks.length;i++)v.textTracks[i].mode='disabled';if(p&&p.unloadModule)p.unloadModule('captions');told++;return}
    if(!p||!p.getOption){told++;return}
    if(p.loadModule)p.loadModule('captions');var l=p.getOption('captions','tracklist')||[];if(!l.length){told++;return}
    var he=/^(he|iw)/,t=l.filter(function(x){return he.test(x.languageCode)})[0];
    if(!t){t=l.filter(function(x){return /^en/.test(x.languageCode)})[0]||l[0];var g=(p.getOption('captions','translationLanguages')||[]).filter(function(x){return he.test(x.languageCode)})[0]||{languageCode:'iw',languageName:'Hebrew'};t=Object.assign({},t,{translationLanguage:g})}
    p.setOption('captions','track',t);told=99}
    setInterval(function(){if(free||told>=14)return;var v=document.querySelector('video');if(!v||v.paused||!(v.currentTime>0))return;try{talk()}catch(x){told++}},300)})()
    """
}

private struct YouTubePlayer: UIViewRepresentable {
    let key: String
    let words: Bool

    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.userContentController.addUserScript(TrailerWords.script(words))
        let w = WKWebView(frame: .zero, configuration: c)
        w.isOpaque = false
        w.backgroundColor = .black
        w.scrollView.isScrollEnabled = false
        let url = "https://www.youtube.com/embed/\(key)?playsinline=1&autoplay=1&rel=0&hl=he" + (words ? "&cc_lang_pref=he&cc_load_policy=1" : "")
        if let u = URL(string: url) {
            var r = URLRequest(url: u)
            // YouTube refuses to play in apps that don't say who they are (error 153).
            r.setValue("https://com.gabriel.popcorn", forHTTPHeaderField: "Referer")
            w.load(r)
        }
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {}

    static func dismantleUIView(_ w: WKWebView, coordinator: ()) {
        w.stopLoading()
        w.loadHTMLString("", baseURL: nil)
    }
}
