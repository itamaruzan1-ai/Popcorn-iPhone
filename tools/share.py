"""Popcorn for iPhone shares its pages with the remote. This copies them and changes what differs; run it after changing them there."""
import os,shutil,glob
R='../TVRemote/App/'; O='App/'
for d in('Pages','Resources'): shutil.rmtree(O+d,ignore_errors=True); os.makedirs(O+d)
def get(f): return open(R+f).read()
def put(n,t,*r):
    for x in r:
        a,b=x[:2]; k=x[2] if len(x)>2 else 1
        assert t.count(a)==k,(n,a[:80],t.count(a)); t=t.replace(a,b)
    open(O+'Pages/'+n,'w').write(t)
def cut(t,a,b):
    i=t.index(a); return t[i:t.index(b,i)]
for f in 'Model/Hubs Model/IsraelHeat Model/TopCharts Model/Novelty Model/Favorites Model/Episodes Net/HebrewText UI/HubIntro UI/TitleLogo UI/PosterFlight UI/OutlineNumber UI/PullDown UI/EdgeBack UI/BottomSearchField'.split(): put(os.path.basename(f)+'.swift',get(f+'.swift'))
put('Taste.swift',get('Model/Taste.swift'))
TV='''            Button { Handoff.shared.toTV(%s) } label: { Label("בטלוויזיה", systemImage: "tv") }
'''
put('WideCards.swift',get('UI/WideCards.swift'),('            Button(action: play) { Label("הפעלה בטלוויזיה", systemImage: "play.fill") }\n','            Button(action: play) { Label("פתיחה ב-Nuvio", systemImage: "play.fill") }\n'+TV%'m'))
put('WatchTodayView.swift',get('UI/WatchTodayView.swift'),
 ('            Button(action: play) { Label("הפעלה בטלוויזיה", systemImage: "play.fill") }\n','            Button(action: play) { Label("פתיחה ב-Nuvio", systemImage: "play.fill") }\n'+TV%'match'),
 ('struct WatchTodayView: View {\n    enum Tab { case discover, search }\n\n    @Environment(\\.dismiss) private var dismiss\n','struct WatchTodayView: View {\n    enum Tab { case discover, search }\n\n'),
 ('.playFlow(flow) { dismiss() }','.playFlow(flow)'),
 ('        .sheet(isPresented: $editingTaste) { TasteView() }\n        .presentationDragIndicator(.visible)\n','        .sheet(isPresented: $editingTaste) { TasteView() }\n'),
 ('        .interactiveDismissDisabled(trip != nil)        // from a title, a pull goes back to the list\n',''),
 ('/// Everything here can be played on the TV with one tap (or by holding a poster).','/// Everything here opens in Nuvio with one tap (or by holding a poster).'),
 ('                    Label("הפעלה בטלוויזיה", systemImage: "play.fill")\n','                    Label("פתיחה ב-Nuvio", systemImage: "play.fill")\n'),
 ('                        .padding(.horizontal, 26)\n','                        .padding(.horizontal, 22)\n'),
 ('                        .background(Capsule().fill(.white))\n                }\n                Button {\n','                        .background(Capsule().fill(.white))\n                }\n                TVKey(match: m, size: 50)\n                Button {\n'),
 ('Text("🔖").font(.system(size: 60))','Image(systemName: "bookmark").font(.system(size: 50, weight: .light)).foregroundStyle(.secondary)'),
 ('"\\(filter.emoji) \\(filter.title) – המובילים"','"\\(filter.title) – המובילים"'),
 ('                            HStack(spacing: 6) {\n                                Text(f.emoji)\n                                Text(f.title)\n                            }\n','                            Text(f.title)\n'),
 ('            if let e = f.emoji { Text(e).font(.title3) }\n',''),
)
m=get('UI/MovieSearchView.swift')
put('TitlePage.swift','import SwiftUI\n\n'+cut(m,'/// A movie or series before playing it','private struct FavoriteDrop'),
 ('busy ? "מפעיל…" : "הפעלה בטלוויזיה"','busy ? "פותח…" : "פתיחה ב-Nuvio"'),
 ('                .disabled(busy)\n                if !seasons.isEmpty && Store.shared.useADB {','                .disabled(busy)\n                TVKey(match: match, size: 54)\n                if !seasons.isEmpty {'))
put('EpisodesView.swift',get('UI/EpisodesView.swift'),('האחרון שהשלט ראה','האחרון שפתחת'),('a tap plays that episode on the TV.\n/// Shown only when asked for (the button next to Play): Nuvio itself remembers where you stopped.','a tap asks where to open it.\n/// Shown only when asked for (the button next to the main one).'))
put('Trailer.swift',get('UI/Trailer.swift'),('    @State private var volumeWasOn = false\n',''),('com.gabriel.tvremote','com.gabriel.popcorn'),
 (cut(get('UI/Trailer.swift'),'        .onAppear {\n            // Meanwhile','    }\n}\n\nprivate struct YouTubePlayer'),''))
l=get('Model/MediaLauncher.swift')
T='import Foundation\nimport UIKit\n\n'+cut(l,'struct MediaMatch:','/// Finds a movie/series')
T+='/// Finds a movie or a series by its name, in Hebrew or in English.\n@MainActor\nenum MediaLauncher {\n    private static var store: Store { Store.shared }\n\n'
T+=cut(l,'    /// Siri writes numbers','    static func search(_ query')+cut(l,'    /// nil = request failed, [] = no results.',"    /// Stremio's public catalog").rstrip()+'\n}\n\n'
T+='@MainActor\n'+l[l.index('final class RecentTitles'):].rstrip()+'\n\n'
T+=cut(get('Model/MovieLibrary.swift'),'/// Small TMDB helper','// MARK: - Siri entity').rstrip()+'\n'
put('Titles.swift',T)
C='import SwiftUI\nimport UIKit\n\n'+cut(get('UI/Components.swift'),'enum Theme {','/// Opening an app from the remote').rstrip()+'\n\n'
C+=cut(get('UI/Components.swift'),'enum Haptics {','/// A press-aware button').rstrip()+'\n\n'
n=get('UI/NowPlayingViews.swift'); C+=n[n.index('struct Poster: View {'):].rstrip()+'\n\n'
C+=cut(get('UI/RemoteView.swift'),'struct TileStyle: ButtonStyle','extension Notification.Name').rstrip()+'\n\n'
C+=cut(get('UI/ActionCard.swift'),'struct CardButton: View {','/// Question with "yes"').rstrip()+'\n\n'
C+=cut(m,'extension View {\n    /// iOS 26 blurs','/// A movie or series before playing it').rstrip()+'\n'
put('Components.swift',C)
for f in glob.glob(R+'Resources/*.mp4'): shutil.copy(f,O+'Resources/')
