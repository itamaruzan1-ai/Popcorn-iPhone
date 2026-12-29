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
TV='''            Button { Handoff.shared.toTV(%s) } label: { Label("הפעלה בטלוויזיה", systemImage: "tv") }
            Button { Handoff.shared.toPhone(%s) } label: { Label("פתיחה ב-Nuvio", systemImage: "arrow.up.forward.app") }
'''
put('WideCards.swift',get('UI/WideCards.swift'),('            Button(action: play) { Label("הפעלה בטלוויזיה", systemImage: "play.fill") }\n','            Button(action: play) { Label("הפעלה", systemImage: "play.fill") }\n'+TV%('m','m')))
put('WatchTodayView.swift',get('UI/WatchTodayView.swift'),
 ('            Button(action: play) { Label("הפעלה בטלוויזיה", systemImage: "play.fill") }\n','            Button(action: play) { Label("הפעלה", systemImage: "play.fill") }\n'+TV%('match','match')),
 ('struct WatchTodayView: View {\n    enum Tab { case discover, search }\n\n    @Environment(\\.dismiss) private var dismiss\n','struct WatchTodayView: View {\n    enum Tab { case discover, search }\n\n'),
 ('        .playFlow(flow) { dismiss() }\n',''),
 ('open: open, play: { flow.ask($0) })\n                        .id(kind)\n','open: { Door.came($0, by: filter); open($0, from: $1) },\n                                 play: { Door.came($0, by: filter); flow.ask($0) })\n                        .id(kind)\n'),
 ('            .id(filter)                     // another category starts from its top\n','            .refreshable { await refresh() }\n            .id(filter)                     // another category starts from its top\n'),
 ('                    ToolbarItem(placement: .primaryAction) {\n                        Button { editingTaste = true }','                    ToolbarItem(placement: .cancellationAction) {\n                        Button { PlayerCenter.shared.settings = true } label: { Image(systemName: "gearshape") }\n                            .accessibilityLabel("הגדרות")\n                    }\n                    ToolbarItem(placement: .primaryAction) {\n                        Button { editingTaste = true }'),
 ('        .sheet(isPresented: $editingTaste) { TasteView() }\n        .presentationDragIndicator(.visible)\n','        .sheet(isPresented: $editingTaste) { TasteView() }\n'),
 ('        .interactiveDismissDisabled(trip != nil)        // from a title, a pull goes back to the list\n',''),
 ('/// Everything here can be played on the TV with one tap (or by holding a poster).','/// Everything here plays with one tap (or by holding a poster).'),
 ('                    Label("הפעלה בטלוויזיה", systemImage: "play.fill")\n','                    Label("הפעלה", systemImage: "play.fill")\n'),
 ('                        .padding(.horizontal, 26)\n','                        .padding(.horizontal, 30)\n'),
 ('                        .background(Capsule().fill(.white))\n                }\n                Button {\n','                        .background(Capsule().fill(.white))\n                }\n                MoreKey(match: m, size: 50)\n                Button {\n'),
 ('Text("🔖").font(.system(size: 60))','Image(systemName: "bookmark").font(.system(size: 50, weight: .light)).foregroundStyle(.secondary)'),
 ('"\\(filter.emoji) \\(filter.title) – המובילים"','"\\(filter.title) – המובילים"'),
 ('                            HStack(spacing: 6) {\n                                Text(f.emoji)\n                                Text(f.title)\n                            }\n','                            Text(f.title)\n'),
 ('            if let e = f.emoji { Text(e).font(.title3) }\n',''),
)
m=get('UI/MovieSearchView.swift')
put('TitlePage.swift','import SwiftUI\n\n'+cut(m,'/// A movie or series before playing it','private struct FavoriteDrop'),
 ('Text(busy ? "מפעיל…" : "הפעלה בטלוויזיה").lineLimit(1).minimumScaleFactor(0.8)','GoOnLabel(match: match, busy: busy)'),
 ('                .disabled(busy)\n                if !seasons.isEmpty && Store.shared.useADB {','                .disabled(busy)\n                MoreKey(match: match, size: 54)\n                if !seasons.isEmpty {'),
 ('                    .id("episodes")\n','                    .environment(\\.openTitle, match)\n                    .id("episodes")\n'))
put('EpisodesView.swift',get('UI/EpisodesView.swift'),('האחרון שהשלט ראה','האחרון שפתחת'),('a tap plays that episode on the TV.\n/// Shown only when asked for (the button next to Play): Nuvio itself remembers where you stopped.','a tap plays it.\n/// Shown only when asked for (the button next to the main one).'))
e=open(O+'Pages/EpisodesView.swift').read()
put('EpisodesView.swift',e,('        .disabled(busy || !e.aired)\n','        .disabled(busy || !e.aired)\n        .contextMenu {\n            if e.aired, let title { EpisodeMenu(match: title, episode: e) }\n        }\n'),('    let play: (Episode) -> Void\n\n','    let play: (Episode) -> Void\n    @Environment(\\.openTitle) private var title\n    @ObservedObject private var watched = Watched.shared\n\n'),
 ('                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))\n','                    .overlay { if let title { EpisodeProgress(match: title, episode: e) } }\n                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))\n'),
 ('Text(detail(e))','Text(title.flatMap { GoOn.left($0, e) } ?? detail(e))'))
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
L=get('UI/LaunchShow.swift')
put('PopcornShow.swift',('import SwiftUI\nimport UIKit\n\n'+cut(L,'/// The poster as a picture, so','/// Popcorn bursts out')+cut(L,'/// One plane of the popcorn world','/// One small burst')+cut(L,'/// The four popped kernels','private extension String')).replace('\nprivate ','\n').rstrip()+'\n')
put('PopcornWorld.swift',get('UI/PopcornWorld.swift'))
for f in glob.glob(R+'Resources/kernel*.png')+glob.glob(R+'Resources/*.jpg')+glob.glob(R+'Resources/*.mp4'): shutil.copy(f,O+'Resources/')
