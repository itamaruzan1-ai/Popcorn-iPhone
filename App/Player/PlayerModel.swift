import AVFoundation
import MediaPlayer
import SwiftUI

/// The owner's choices for the player.
enum Prefs {
    private static var d: UserDefaults { .standard }
    static var language: String { d.string(forKey: "subtitleLanguage") ?? "he" }            // "" for none
    static var auto: Bool { d.object(forKey: "autoSource") as? Bool ?? true }
    static var most: Int { d.object(forKey: "mostLines") as? Int ?? 2160 }
    static var mostMobile: Int { d.object(forKey: "mostLinesMobile") as? Int ?? 1080 }
    static var jump: Double { Double(d.object(forKey: "jump") as? Int ?? 10) }
    static var next: Bool { d.object(forKey: "autoNext") as? Bool ?? true }
    static var sync: Bool { d.object(forKey: "autoSync") as? Bool ?? true }
    static var original: Bool { d.object(forKey: "originalSound") as? Bool ?? true }
    static var floats: Bool { d.object(forKey: "autoFloat") as? Bool ?? true }
    static var behind: Bool { d.object(forKey: "playBehind") as? Bool ?? false }
}

struct PlayRequest: Identifiable, Equatable {
    let match: MediaMatch
    var episode: Episode?
    var choose = false                  // show the sources first
    var id: String { match.id + (episode?.id ?? "") }
}

/// Only what changes many times a second, so that the rest of the page isn't drawn again with it.
@MainActor
final class PlayerClock: ObservableObject {
    @Published var time = 0.0
    @Published var buffered = 0.0
    @Published var speed = 0.0                  // bytes a second
    @Published var filled = 0                   // percent, while it waits
    @Published var words = ""
}

/// One sitting: finds the sources, starts the best one, goes to another when it fails, and remembers where it stopped.
@MainActor
final class PlayerModel: ObservableObject {
    enum Stage: Equatable { case looking, choosing, starting, on, trouble(String) }

    @Published private(set) var match: MediaMatch
    @Published private(set) var episode: Episode?
    @Published private(set) var stage: Stage = .looking
    @Published private(set) var sources: [Source] = []
    @Published private(set) var pending = 0                     // add-ons that haven't answered yet
    @Published private(set) var remark: String?                 // a passing word: "עובר למקור הבא"
    @Published private(set) var tried = 0                       // how many sources were started this time
    @Published private(set) var source: Source?
    @Published private(set) var engine: (any PlayerEngine)?
    @Published private(set) var length = 0.0
    @Published private(set) var paused = false
    @Published private(set) var waiting = true
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var outer: [OuterSubtitle] = []
    @Published private(set) var picked: OuterSubtitle?
    @Published private(set) var next: Episode?
    @Published var closing = false
    @Published var filled = false { didSet { engine?.fill(filled) } }
    @Published var rate = 1.0 { didSet { engine?.speed(rate); tellPhone() } }
    @Published private(set) var floating = false
    @Published private(set) var standing = false        // the app is being left: the words are already in the small frames
    @Published private(set) var wordsHere = 0           // counts the files of words that were loaded
    @Published private(set) var synced = false          // by itself, from the track inside the video
    @Published var delay = 0.0 { didSet { engine?.subtitles(style, delay: delay) } }
    @Published var style = SubtitleStyle.saved {
        didSet {
            SubtitleStyle.saved = style
            engine?.subtitles(style, delay: delay)
            (engine as? MPVEngine)?.words(clock.words)
        }
    }
    let clock = PlayerClock()
    let glimpse = Glimpse()
    enum Fitting: Equatable { case idle, working, done(Double), none(String) }
    @Published private(set) var fitting = Fitting.idle
    @Published private(set) var seasons: [Int] = []

    private var ids: [String] = []
    private var cues: [Cue] = []
    private var plainCues: [Cue] = []           // as they are in the file
    private var timeline: (id: String, lines: [Timeline.Reference])?
    private var fitter: Task<Void, Never>?
    private var stalls: [Date] = []
    private var measured = 0
    private var told = Date.distantPast
    private static var heavy: (rate: Double, at: Date)?         // bytes a second that the network couldn't carry
    private var failed = Set<String>()
    private var apart = Set<String>()           // sources that Apple's player refused
    private var group: String?                  // the release that played last
    private var original = ""                   // the language the film was made in
    private var minutes: Int?                   // how long it should be
    private var notices = 0                     // sources that gave a short clip with a message
    private var foreign: Source?                // plays, but only dubbed; for when there is nothing better
    private var ownChoice = false               // this source was chosen by hand
    private var soundSet = false
    private var asked = false                   // the add-ons said which words they have
    private var begunAt = 0.0
    private var begun = Date()
    private var work: Task<Void, Never>?
    private var guardian: Task<Void, Never>?
    private var words: Task<Void, Never>?
    private var chosenWords = false             // by hand: nothing is chosen instead
    @Published private(set) var broken: [String: String] = [:]      // files of words that didn't open, and why
    private var lastNotice = -1.0
    private var goal: Double?                   // where a seek is on its way to
    private var goalSet = Date()
    private var lines: [Double] = []            // when lines inside the video began
    private var byHand = false                  // the owner set the time himself
    private var floatSoon = false
    private var last = Date()
    private var unsaved = 0.0
    private var listeners: [NSObjectProtocol] = []

    init(_ r: PlayRequest) {
        match = r.match
        episode = r.episode
        open(choose: r.choose || !Prefs.auto)
        phone()
    }

    var type: String { match.type }
    var title: String { match.title }
    var subtitle: String? { episode.map { e in [e.label, e.name].compactMap { $0 }.joined(separator: " · ") } }
    var isTV: Bool { type == "series" }

    // MARK: finding

    private func open(choose: Bool) {
        work?.cancel()
        stage = .looking
        sources = []
        failed = []
        tried = 0
        notices = 0
        foreign = nil
        outer = []
        picked = nil
        cues = []
        next = nil
        chosenWords = false
        broken = [:]
        lines = []
        byHand = false
        synced = false
        delay = 0
        clock.words = ""
        work = Task {
            guard AddonStore.shared.addons.contains(where: \.on) else {
                stage = .trouble("עוד אין תוספים. מוסיפים אותם בהגדרות של פופקורן.")
                return
            }
            if isTV && episode == nil { episode = await start() }
            async let facts: Void = about()
            let known = await number()
            await facts
            guard let imdb = known else {
                if !Task.isCancelled { stage = .trouble("לא הצלחתי לזהות את הכותר. כדאי לבדוק את החיבור.") }
                return
            }
            let tail = episode.map { ":\($0.season):\($0.number)" } ?? ""
            ids = [imdb.hasPrefix("tt") ? imdb + tail : nil, match.tmdb.map { "tmdb:\($0)" + tail }].compactMap { $0 }
            if let e = episode { Task { next = await after(e) } }
            let asked = AddonStore.shared.addons.filter { $0.on && $0.pick("stream", type: type, from: ids) != nil }.map(\.id), first = asked.first
            pending = asked.count
            var torrents = 0, silent: [String] = [], answers: [String: [Source]] = [:]
            let order = AddonStore.shared.addons.map(\.id)
            await AddonStore.shared.sources(type: type, ids: ids) { [weak self] a in
                guard let self, !Task.isCancelled else { return }
                pending -= 1
                torrents += a.torrents
                if a.failed { silent.append(a.addon.name) }
                answers[a.addon.id] = a.sources
                sources = order.flatMap { answers[$0] ?? [] }
                if choose { if !sources.isEmpty && stage == .looking { stage = .choosing } }
                // The first add-on of the list is the owner's favourite: once it answered there is nothing to wait for.
                else if stage == .looking, let first,
                        answers[first]?.isEmpty == false, let s = best() { play(s) }
            }
            guard !Task.isCancelled, stage == .looking else { return }
            pending = 0
            if let s = best() { play(s) } else {
                stage = .trouble(!silent.isEmpty ? "אין תשובה מ-\(silent.joined(separator: ", "))"
                                 : torrents > 0 ? "יש רק מקורות טורנט, והם לא נתמכים" : "לא נמצאו מקורות")
            }
        }
    }

    func again() { open(choose: false) }

    /// The episode to go on with: the one that was stopped, or the one opened last, or the first.
    private func start() async -> Episode? {
        guard let id = match.tmdb else { return nil }
        let at = Episodes.last(show: id) ?? Episode(season: 1, number: 1)
        return await Episodes.load(show: id, season: at.season)?.first { $0.number == at.number } ?? at
    }

    private func number() async -> String? {
        if let i = match.imdb { return i }
        guard let id = match.tmdb else { return nil }
        for _ in 0..<2 {
            if let d = await TMDB.get("/\(isTV ? "tv" : "movie")/\(id)/external_ids") { return d["imdb_id"] as? String ?? "tmdb" }
        }
        return nil
    }

    /// The language it was made in and its length: by these a dubbed source, or one that isn't the film at all, gives itself away.
    private func about() async {
        minutes = episode?.minutes
        original = ""
        guard let id = match.tmdb, let d = await TMDB.get("/\(isTV ? "tv" : "movie")/\(id)") else { return }
        if minutes == nil { minutes = d["runtime"] as? Int ?? (d["episode_run_time"] as? [Int])?.first }
        if minutes ?? 0 < 1 { minutes = nil }
        original = Language.plain(d["original_language"] as? String ?? "")
        if isTV { seasons = Episodes.seasons(in: d) }
    }

    /// A few seconds that say "the file is still being downloaded" come in place of the film. No film is that short.
    private func isNotice(_ l: Double) -> Bool {
        l > 0 && l < (minutes.map { min(600, Double($0) * 60 * 0.35) } ?? (isTV ? 120 : 600))
    }

    private func after(_ e: Episode) async -> Episode? {
        guard let id = match.tmdb else { return nil }
        if let n = await Episodes.load(show: id, season: e.season)?.first(where: { $0.number == e.number + 1 }) { return n.aired ? n : nil }
        guard let n = await Episodes.load(show: id, season: e.season + 1)?.first else { return nil }
        return n.aired ? n : nil
    }

    /// The add-ons already put their lists in order. From them: the same release as the last episode, else the first that isn't too large for this network.
    private func best() -> Source? {
        let left = sources.filter { !failed.contains($0.id) }
        let most = NetState.shared.mobile ? min(Prefs.most, Prefs.mostMobile) : Prefs.most
        // What its own text says is dubbed, or still on its way to the server, waits for last.
        func dubbed(_ s: Source) -> Bool {
            Prefs.original && !original.isEmpty && !s.facts.tongues.isEmpty && !s.facts.tongues.contains(original) && !s.facts.tongues.contains("*")
        }
        let good = left.filter { !$0.facts.slow && !dubbed($0) }
        let fit = good.filter(fits)
        // Nothing is light enough: the lightest stops the least.
        if fit.isEmpty, let s = good.min(by: { (rate($0) ?? .infinity) < (rate($1) ?? .infinity) }) { return s }
        for pool in [fit, left.filter { !dubbed($0) }, left] {
            if let group, let s = pool.first(where: { $0.group == group }) { return s }
            if let s = Self.finest(pool, most: most) { return s }
        }
        return nil
    }

    /// The sharpest that is allowed; of those an IMAX version, which has more of the picture; of those the first in the add-ons' own order.
    private static func finest(_ list: [Source], most: Int) -> Source? {
        let allowed = list.filter { $0.facts.lines <= most }
        return (allowed.isEmpty ? list : allowed).enumerated().max { a, b in
            (a.element.facts.lines, a.element.facts.imax ? 1 : 0, -a.offset) < (b.element.facts.lines, b.element.facts.imax ? 1 : 0, -b.offset)
        }?.element
    }

    /// What this network was seen to carry, on Wi-Fi and outside it apart. Kept for a day.
    private static var carries: Double? {
        get {
            let d = UserDefaults.standard, k = NetState.shared.mobile ? "carries.mobile" : "carries.wifi"
            guard let at = d.object(forKey: k + ".at") as? Date, Date().timeIntervalSince(at) < 86400 else { return nil }
            return d.object(forKey: k) as? Double
        }
        set {
            let d = UserDefaults.standard, k = NetState.shared.mobile ? "carries.mobile" : "carries.wifi"
            d.set(newValue, forKey: k)
            d.set(Date(), forKey: k + ".at")
        }
    }
    /// It will play without stopping, as far as is known. A film isn't even: its busy parts take more than its average.
    private func fits(_ s: Source) -> Bool {
        guard !tooHeavy(s) else { return false }
        guard let r = rate(s), let c = Self.carries else { return true }
        return r * 1.35 < c
    }
    private func came(_ v: Double) {
        clock.speed = clock.speed == 0 ? v : clock.speed * 0.7 + v * 0.3
        measured += 1
        guard measured >= 8, Date().timeIntervalSince(told) > 10 else { return }
        told = Date()
        Self.carries = Self.carries.map { $0 * 0.6 + clock.speed * 0.4 } ?? clock.speed
    }
    /// 0: it will stop, 1: just enough, 2: more than enough.
    var health: Int {
        guard let s = source, let r = rate(s), clock.speed > 0 else { return 2 }
        return clock.buffered - clock.time > 60 || clock.speed > r * 1.35 ? 2 : clock.speed > r ? 1 : 0
    }

    private func rate(_ s: Source) -> Double? {
        let seconds = length > 0 && s == source ? length : Double(minutes ?? (isTV ? 45 : 110)) * 60
        return s.size.flatMap { seconds > 0 ? Double($0) / seconds : nil }
    }
    /// For a while after a source kept stopping, others as large are not the first choice.
    private func tooHeavy(_ s: Source) -> Bool {
        guard let h = Self.heavy, Date().timeIntervalSince(h.at) < 1200, let r = rate(s) else { return false }
        return r > h.rate * 0.7
    }

    /// The film stopped to load. Twice in two minutes means that this source is more than the network can carry.
    private func ranOut(_ speed: Double) {
        guard stage == .on, Date().timeIntervalSince(begun) > 8, Date().timeIntervalSince(goalSet) > 6, let s = source else { return }
        stalls = (stalls + [Date()]).filter { Date().timeIntervalSince($0) < 120 }
        guard stalls.count >= 2 else { return }
        stalls = []
        let now = rate(s) ?? 0, most = speed > 50_000 ? min(now * 0.7, speed * 0.85) : now * 0.6
        guard now > 0 else { return say("הרשת איטית למקור הזה") }
        Self.heavy = (now, Date())
        let lighter = sources.filter { !failed.contains($0.id) && !$0.facts.slow && $0 != s && (rate($0) ?? .infinity) < now * 0.75 }
        guard let n = Self.finest(lighter.filter { (rate($0) ?? .infinity) <= most }, most: Prefs.most) ?? lighter.min(by: { (rate($0) ?? 0) < (rate($1) ?? 0) }) else { return say("הרשת איטית למקור הזה, ואין קל יותר") }
        say("הרשת איטית למקור הזה, עובר לקל יותר")
        play(n, from: clock.time)
    }

    // MARK: playing

    func play(_ s: Source, from: Double? = nil, chosen: Bool = false) {
        if source != s || stage == .on { tried += 1 }
        ownChoice = chosen || (ownChoice && source == s)
        soundSet = false
        let at = from ?? (stage == .on || stage == .starting ? clock.time : Watched.shared.spot(match, episode))
        // Apple's window has no place for the add-ons' words. Where the film should go on in a window with them, mpv plays from the start.
        let apple = s.isApple && !apart.contains(s.id) && !(Prefs.floats && !Prefs.language.isEmpty && s.url.pathExtension.lowercased() != "m3u8")
        begunAt = at
        begun = Date()
        asked = false
        measured = 0
        clock.speed = 0
        clock.filled = 0
        stalls = []
        fitter?.cancel()
        fitting = .idle
        length = 0
        source = s
        stage = .starting
        waiting = true
        tracks = []
        goal = nil
        clock.time = at
        clock.buffered = 0
        if engine == nil || (engine is AppleEngine) != apple {
            engine?.stop()
            if apple { engine = AppleEngine() } else { engine = MPVEngine() }
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        engine?.tell = { [weak self] e in self?.heard(e) }
        (engine as? MPVEngine)?.prefer(Prefs.original ? original : "")
        engine?.load(s.url, headers: s.headers, at: at)
        engine?.speed(rate)
        engine?.fill(filled)
        engine?.subtitles(style, delay: delay)
        watchOver(30)
        words?.cancel()
        words = Task {
            let list = await AddonStore.shared.subtitles(type: type, ids: ids, for: s)
            guard !Task.isCancelled else { return }
            outer = list
            asked = true
            choose()
        }
        RecentTitles.shared.add(match)
        if let e = episode, let id = match.tmdb { Episodes.remember(show: id, season: e.season, number: e.number) }
    }

    /// A source that gives nothing for so long is left for the next one.
    private func watchOver(_ seconds: Double) {
        guardian?.cancel()
        guardian = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { fail() }
        }
    }

    private func fail() {
        guard let s = source else { return }
        guardian?.cancel()
        let at = clock.time
        if s.isApple && !apart.contains(s.id) {         // mpv may know what Apple's doesn't
            apart.insert(s.id)
            return play(s, from: at)
        }
        leave(s, at: at, saying: "המקור לא מגיב, עובר לבא")
    }

    /// On to the next source. Messages come at once, so more of those may be passed over.
    private func leave(_ s: Source, at: Double, saying: String) {
        guardian?.cancel()
        failed.insert(s.id)
        if failed.count - notices < 6, notices < 12, let n = best() {
            say(saying)
            play(n, from: at)
        } else if let f = foreign {
            foreign = nil
            say("לא נמצא מקור עם השמע המקורי")
            play(f, from: at, chosen: true)
        } else {
            engine?.stop()
            engine = nil
            stage = .trouble(notices > 0 && notices == failed.count ? "המקורות עוד יורדים לשרת. כדאי לנסות שוב בעוד כמה דקות, או לבחור אחר מהרשימה."
                             : "אף מקור לא עבד. אפשר לבחור אחר מהרשימה.")
        }
    }

    /// Only a message came. Apple's player and mpv would both show it, so there is no second try.
    private func passNotice() {
        guard let s = source, !failed.contains(s.id) else { return }
        notices += 1
        leave(s, at: begunAt, saying: "המקור לא מוכן, עובר לבא")
    }

    // MARK: the sound

    /// The film speaks its own language. A source that has only another one is left, unless the owner chose it.
    private func hearOriginal() {
        guard Prefs.original, !original.isEmpty, !soundSet else { return }
        let all = tracks.filter { $0.kind == .audio }
        guard !all.isEmpty else { return }
        soundSet = true
        func extra(_ t: Track) -> Bool { t.name.range(of: "comment|descri|director|isolated", options: [.regularExpression, .caseInsensitive]) != nil }
        let mine = all.filter { Language.plain($0.language) == original }, unknown = all.filter { ["", "und", "mul", "mis", "zxx", "qaa"].contains($0.language) }
        if let t = mine.first(where: { $0.on && !extra($0) }) ?? mine.first(where: { !extra($0) }) ?? mine.first ?? unknown.first(where: \.on) ?? unknown.first {
            if !t.on { engine?.pick(t, kind: .audio); mark(t.id, .audio) }
        } else if !ownChoice, let s = source {
            if foreign == nil { foreign = s }
            leave(s, at: max(begunAt, clock.time), saying: "אין במקור הזה שמע מקורי, עובר לבא")
        }
    }

    func say(_ s: String) {
        withAnimation { remark = s }
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if remark == s { withAnimation { remark = nil } }
        }
    }

    private func heard(_ e: EngineEvent) {
        switch e {
        case .ready(let l):
            // What is left of the source before, on its way when this one began.
            if Date().timeIntervalSince(begun) < 0.15, l == lastNotice { return }
            if isNotice(l) { lastNotice = l; return passNotice() }
            if l > 0 { length = l }
            if stage == .starting && l > 0 { stage = .on }
            guardian?.cancel()
            tellPhone()
            if floatSoon { floatSoon = false; engine?.float() }
        case .time(let t): if stage != .starting || Date().timeIntervalSince(begun) > 0.4 { moved(t) }
        case .buffered(let t): clock.buffered = t
        case .speed(let v): came(v)
        case .filling(let p): clock.filled = p
        case .slow(let v): ranOut(v)
        case .waiting(let on):
            guard waiting != on else { return }
            waiting = on
            if stage == .on { if on { watchOver(40) } else { guardian?.cancel() } }
        case .paused(let on):
            paused = on
            last = Date()
            if on { guardian?.cancel(); Watched.shared.save() }
            tellPhone()
        case .tracks(let l):
            let new = tracks.isEmpty && !l.isEmpty
            tracks = l
            if new { choose(); listen() }
            hearOriginal()
        case .line(let t): heardLine(t)
        case .floating(let on): floating = on
        case .note(let s): say(s)
        case .ended: finished()
        case .failed: fail()
        }
    }

    private func moved(_ t: Double) {
        if let g = goal { if abs(t - g) > 3 && Date().timeIntervalSince(goalSet) < 4 { return }; goal = nil }        // still telling about the old place
        if stage == .starting {
            guard length > 0 || t > begunAt + 1 else { return }       // until its length is known it may be only a message
            stage = .on
            guardian?.cancel()
        }
        clock.time = t
        if picked != nil {
            let now = SubtitleFile.at(t - delay, in: cues)
            if now != clock.words {
                clock.words = now
                (engine as? MPVEngine)?.words(now)
            }
        }
        let passed = Date().timeIntervalSince(last)
        guard passed >= 5 else { return }
        last = Date()
        Watched.shared.put(match, episode, at: t, length: length, minutes: passed < 20 ? passed / 60 : 0)
        unsaved += passed
        if unsaved > 30 { unsaved = 0; Watched.shared.save() }
    }

    private func finished() {
        guard length > 0 else {
            if stage == .starting { passNotice() }
            return
        }
        if clock.time < length * 0.8 { return fail() }          // the source was cut off in the middle
        Watched.shared.put(match, episode, at: length, length: length, minutes: 0)
        Watched.shared.save()
        if let n = next {
            if let id = match.tmdb { Episodes.remember(show: id, season: n.season, number: n.number) }
            if Prefs.next { return go(n) }
        }
        closing = true
    }

    /// Another episode, from the same release where there is one.
    func go(_ e: Episode) {
        keep()
        group = source?.group
        engine?.pause()
        guardian?.cancel()
        words?.cancel()
        episode = e
        ownChoice = false
        length = 0
        clock.time = 0
        open(choose: false)
    }

    // MARK: control

    func toggle() { paused ? engine?.play() : engine?.pause() }
    func seek(_ t: Double) {
        let to = max(0, length > 0 ? min(t, length - 1) : t)
        goal = to
        goalSet = Date()
        clock.time = to
        clock.words = ""
        engine?.seek(to)
        tellPhone()
    }
    func jump(_ s: Double) { seek((goal ?? clock.time) + s) }
    func pick(_ t: Track) { if t.kind == .audio { soundSet = true }; engine?.pick(t, kind: t.kind); mark(t.id, t.kind); if t.kind == .subtitle { chosenWords = true; own(nil) } }
    func pick(_ s: OuterSubtitle?) {
        chosenWords = true
        engine?.pick(nil, kind: .subtitle)
        mark(nil, .subtitle)
        own(s)
    }
    private func mark(_ id: String?, _ kind: Track.Kind) { for i in tracks.indices where tracks[i].kind == kind { tracks[i].on = tracks[i].id == id } }

    // MARK: in time

    /// By the owner. From then on nothing changes it by itself.
    func shift(_ to: Double) {
        byHand = true
        synced = false
        delay = min(300, max(-300, (to * 100).rounded() / 100))
    }
    /// "This is what they are saying now."
    func now(_ c: Cue) { shift(clock.time - c.from) }
    /// The lines around this moment, to choose from.
    var around: [Cue] {
        let t = clock.time - delay
        return cues.filter { $0.from > t - 120 && $0.from < t + 180 }
    }
    var canChoose: Bool { !cues.isEmpty }

    /// A track inside the video, of any language, keeps the time for the add-ons' words.
    private func listen() {
        guard let m = engine as? MPVEngine else { return }
        m.listen(Prefs.sync && picked != nil ? tracks.first { $0.kind == .subtitle && !$0.on } : nil)
    }
    private func heardLine(_ t: Double) {
        if case .done = fitting { return }         // the whole file is in place already
        guard Prefs.sync, !byHand, picked != nil, !cues.isEmpty, !lines.contains(where: { abs($0 - t) < 0.05 }) else { return }
        lines = (lines + [t]).suffix(16)
        guard let d = Sync.delay(lines, cues) else { return }
        if abs(d - delay) > 0.15 {
            delay = (d * 100).rounded() / 100
            say("הכתוביות סונכרנו")
        }
        synced = true
    }

    /// The times of the whole file, by the subtitles inside the video. `asked`: by the owner, who also wants to know how it ended.
    func fit(asked: Bool = false) {
        guard let s = source, picked != nil, !plainCues.isEmpty else { return }
        fitter?.cancel()
        fitting = .working
        let file = plainCues
        fitter = Task {
            if timeline?.id != s.id { timeline = (s.id, await Timeline.load(s.url, headers: s.headers)) }
            guard !Task.isCancelled, source == s, let lines = timeline?.lines else { return }
            guard !lines.isEmpty else {
                timeline = nil
                fitting = .none("בסרטון הזה אין רשימת זמנים. הסנכרון ימשיך לפי מה שנשמע, תוך כדי צפייה.")
                return
            }
            let f = await Task.detached { Sync.fit(file, to: lines) }.value
            guard !Task.isCancelled, source == s, plainCues == file else { return }
            guard let f else {
                fitting = .none("הכתוביות האלה לא מתאימות לגרסה הזאת של הסרט. כדאי לנסות אחרות מהרשימה.")
                return
            }
            guard asked || !byHand else { return fitting = .idle }
            byHand = false
            delay = 0
            cues = f.cues
            synced = true
            fitting = .done(f.shift)
            (engine as? MPVEngine)?.listen(nil)
            if asked || abs(f.shift) > 0.25 { say("הכתוביות סונכרנו") }
        }
    }

    /// The small pictures over the bar. Not while the film itself hardly comes through.
    func peekReady() { if stage == .on, stalls.isEmpty, !NetState.shared.mobile, Date().timeIntervalSince(begun) > 10, let s = source { glimpse.open(s) } }
    func peek(_ at: Double) { if let s = source { glimpse.open(s); glimpse.look(at) } }

    func float() {
        // Apple's window has no place for the add-ons' words, mpv's has.
        if engine is AppleEngine, picked != nil, let s = source {
            apart.insert(s.id)
            floatSoon = true
            return play(s, from: clock.time)
        }
        engine?.float()
    }

    private func own(_ s: OuterSubtitle?) {
        picked = s
        cues = []
        plainCues = []
        fitter?.cancel()
        fitting = .idle
        clock.words = ""
        lines = []
        (engine as? MPVEngine)?.words("")
        (engine as? AppleEngine)?.alone(s == nil)
        listen()
        guard let s else { return }
        Task {
            let r = await SubtitleFile.load(s.url)
            guard picked == s else { return }
            cues = r.cues
            plainCues = r.cues
            guard let trouble = r.trouble else {
                wordsHere += 1
                if Prefs.sync { fit() }
                return
            }
            broken[s.id] = trouble
            picked = nil
            // Another file in the same language, a few times.
            if !chosenWords, broken.count < 6, let n = outer.first(where: { $0.language == s.language && broken[$0.id] == nil }) { return own(n) }
            // mpv knows more kinds of files.
            if let m = engine as? MPVEngine {
                let had = tracks.filter { $0.kind == .subtitle }.count
                m.add(s.url)
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if tracks.filter({ $0.kind == .subtitle }).count > had || picked != nil { return }
            }
            say("הכתוביות לא נטענו: \(trouble)")
        }
    }

    /// Inside the video they are always in time, so those come first; then the add-ons'.
    private func choose() {
        let want = Prefs.language
        guard !chosenWords, !want.isEmpty else { return }
        if let t = tracks.first(where: { $0.kind == .subtitle && $0.language == want }) {
            if !t.on { engine?.pick(t, kind: .subtitle); mark(t.id, .subtitle) }
            own(nil)
        } else if picked == nil, let s = outer.first(where: { $0.language == want && broken[$0.id] == nil }) {
            engine?.pick(nil, kind: .subtitle)
            mark(nil, .subtitle)
            own(s)
        } else if picked == nil, asked, want == "he" {
            // No Hebrew anywhere: English is better than nothing.
            if let t = tracks.first(where: { $0.kind == .subtitle && $0.language == "en" }) {
                if !t.on { engine?.pick(t, kind: .subtitle); mark(t.id, .subtitle) }
            } else if let s = outer.first(where: { $0.language == "en" && broken[$0.id] == nil }) { own(s) }
        }
    }

    // MARK: the phone

    /// The lock screen, the earphones, calls, and leaving the app.
    private func phone() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.engine?.play() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.engine?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        for (command, sign) in [(c.skipForwardCommand, 1.0), (c.skipBackwardCommand, -1.0)] {
            command.preferredIntervals = [NSNumber(value: Prefs.jump)]
            command.addTarget { [weak self] _ in Task { @MainActor in self?.jump(sign * Prefs.jump) }; return .success }
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(t) }
            return .success
        }
        let n = NotificationCenter.default
        listeners = [
            n.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.leaving(true) } },
            n.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.leaving(false) } },
            n.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.behind(true) } },
            n.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.behind(false) } },
            n.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
                if began { Task { @MainActor in self?.engine?.pause() } }
            },
            n.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let gone = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                if gone { Task { @MainActor in self?.engine?.pause() } }       // the earphones were pulled out
            },
        ]
    }

    /// A swipe up: the film goes on in the floating window.
    private func leaving(_ on: Bool) {
        guard let m = engine as? MPVEngine else { return }
        if on { if Prefs.floats && stage == .on && !paused { m.leaving(true) } } else { m.leaving(false) }
        standing = m.standing
    }

    private func behind(_ on: Bool) {
        keep()
        guard let m = engine as? MPVEngine else { return }
        if on && m.standing {
            // The phone opens the window by itself in a moment. If it didn't (the screen was locked, or it isn't allowed), the film waits.
            let time = UIApplication.shared.beginBackgroundTask()
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if m.standing && UIApplication.shared.applicationState == .background && !Prefs.behind { m.pause() }
                UIApplication.shared.endBackgroundTask(time)
            }
            return
        }
        guard !m.behind(on) else { return }
        if on && !Prefs.behind { m.pause() }
        m.picture(!on)
    }

    private var art: MPMediaItemArtwork?
    /// The phone asks for the picture away from the main thread.
    nonisolated private static func artwork(_ p: UIImage) -> MPMediaItemArtwork { MPMediaItemArtwork(boundsSize: p.size) { _ in p } }
    private func tellPhone() {
        var i: [String: Any] = [MPMediaItemPropertyTitle: title, MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time, MPMediaItemPropertyPlaybackDuration: length,
                                MPNowPlayingInfoPropertyPlaybackRate: paused ? 0 : rate]
        if let s = subtitle { i[MPMediaItemPropertyArtist] = s }
        if let art { i[MPMediaItemPropertyArtwork] = art } else if let u = match.poster {
            Task {
                guard art == nil, let p = await Pictures.shared.load(u) else { return }
                art = Self.artwork(p)
                tellPhone()
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = i
    }

    private func keep() {
        if stage == .on, clock.time > 5 { Watched.shared.put(match, episode, at: clock.time, length: length, minutes: 0) }
        Watched.shared.save()
    }

    func close() {
        keep()
        work?.cancel()
        guardian?.cancel()
        words?.cancel()
        fitter?.cancel()
        glimpse.close()
        engine?.stop()
        engine = nil
        listeners.forEach(NotificationCenter.default.removeObserver)
        listeners = []
        let c = MPRemoteCommandCenter.shared()
        for x in [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.skipForwardCommand, c.skipBackwardCommand, c.changePlaybackPositionCommand] { x.removeTarget(nil) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
